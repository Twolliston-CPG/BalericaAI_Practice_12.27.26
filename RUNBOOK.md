# Runbook: app1 AWS infrastructure

Covers the root Terraform configuration only, not `class5/`, `iac/`, `mcp/` or `yaml/`.
Written 2026-12-27, updated 2026-12-28. Build steps are reconstructed from git history and the `.tf` files.

## At a glance

| Item | Value |
|---|---|
| Region | `eu-west-1` |
| AWS provider | `hashicorp/aws ~> 3.0` |
| State | S3 bucket `terraformdatafilesdec01tw` (`us-east-1`), key `master/BalericaAI_Practice_12.27.26/state` |
| Deploy | `.github/workflows/terraform-apply.yml`: push to `main` or manual run |
| Teardown | `.github/workflows/terraform-destroy.yml`: manual run, type `DESTROY` |

## Prerequisites

- Terraform and the AWS CLI installed, with AWS credentials configured
- The S3 state bucket already exists (the root configuration does not create it)
- GitHub repository secrets `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`
- `README.md` links a prerequisite check script

## Build steps

| # | Step | File | What it defines | Commit |
|---|---|---|---|---|
| 1 | Provider and VPC | `0-Auth.tf`, `1-VPC.tf` | AWS provider; VPC `app1`, `10.32.0.0/16` | `cd61005` |
| 2 | Subnets and backend | `2-Subnets.tf`, `A-backend.tf` | 3 public subnets (`10.32.1-3.0/24`) and 3 private (`10.32.11-13.0/24`) across `eu-west-1a/b/c`; S3 backend | `4cc1963` |
| 3 | Internet gateway | `3-IGW.tf` | Internet gateway on the VPC | `c1472ee` |
| 4 | NAT gateway | `4-NAT.tf` | Elastic IP and one NAT gateway in public subnet `1a` | `bccf455` |
| 5 | Route tables | `5-Route.tf` | Public routes to the internet gateway, private routes to the NAT gateway, 6 associations | `4968e74` |
| 6 | Security groups | `6-SG01-All.tf` | `app1-sg01-servers` (80, 22, 3389) and `app1-sg02-LB01` (80) | `b08a42d` |
| 7 | Key pair | `7-keypair.tf` | EC2 key pair `MyLinuxBox` | `8002971` |
| 8 | Launch template | `8-launchtemplate.tf` | `t2.micro` with an Apache web page set up by user data | `8002971` |
| 9 | Target group | `9-TargetGroup.tf` | `app1-target-group`: HTTP 80, instance targets, health check on `/` | `840150f` |
| 10 | Load balancer | `10-LoadBalancer.tf` | Public ALB `app1-load-balancer` in the 3 public subnets; HTTP 80 listener forwarding to `app1_tg`; output `lb_dns_name` | `a4f09bc`, `2a4c792`, `2cb9890` |
| 11 | Auto scaling group | `11-AutoScalingGroup.tf` | ASG across the 3 private subnets (min 3, desired 6, max 15), registered with `app1_tg`; CPU target tracking at 75% | `776976f` (as `10-AutoScalingGroup.tf`) |
| 12 | WAF | `12-WAF.tf` | **Empty file, no resources yet** | `a3ca9c1` |

Instances come from the auto scaling group (step 11), which uses the launch template from step 8. The load balancer serves the web page over HTTP only.

Last CI apply: `2cb9890` on 2026-12-28, successful, 1 added (HTTP listener), 1 changed (desired capacity 3 to 6). DNS name: `app1-load-balancer-221864024.eu-west-1.elb.amazonaws.com`.

## Step 7 option: let Terraform create the key (`11-Key.tf`)

For a future run, `class5/11-Key.tf` can replace `7-keypair.tf`, with no `ssh-keygen` and no `.pub` file. It only generates the key, so it also needs an `aws_key_pair` resource to register it with AWS.

1. Copy `class5/11-Key.tf` to the repo root and remove `7-keypair.tf`.
2. Add this to the copied `11-Key.tf`:

   ```hcl
   resource "aws_key_pair" "my_linux_box" {
     key_name   = "MyLinuxBox"
     public_key = tls_private_key.MyLinuxBox.public_key_openssh
   }
   ```

   The name `my_linux_box` matches `8-launchtemplate.tf`, so that file does not change.
3. Run `terraform init` (it downloads the `tls` provider), then deploy as usual.
4. After the apply, save the private key from the repo root:

   ```bash
   mkdir -p ~/.ssh
   terraform output -raw private_key > ~/.ssh/MyLinuxBox-tf
   chmod 600 ~/.ssh/MyLinuxBox-tf
   ```

**Trade-off:** the private key is stored in the Terraform state in S3, and anyone who can read the state can get it. This is fine for a lab; for anything real, keep `7-keypair.tf`.

**On a running stack:** switching replaces the key pair, and running instances keep the old key.

This combination passed `terraform validate` on 2026-12-28; it has not been applied.

## Step 10: certificate blocks to delete

`10-LoadBalancer.tf` started as [`class5/9-LoadBalancer.tf`](https://github.com/BalericaAI/tf_demo/blob/main/class5/9-LoadBalancer.tf). Without an issued certificate, delete exactly these two blocks from the original. Line numbers refer to the original file.

**Delete block 1: lines 33-37**

```hcl
data "aws_acm_certificate" "cert" {
  domain   = "balerica-aisecops.com"
  statuses = ["ISSUED"]
  most_recent = true
}
```

**Delete block 2: lines 40-53**

```hcl
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app1_alb.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-2016-08"  # or whichever policy suits your requirements
  certificate_arn   = data.aws_acm_certificate.cert.arn



  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app1_tg.arn
  }
}
```

Without block 1 the plan fails with `No certificate for domain "balerica-aisecops.com" found in this region`. Block 2 has to go too, because it refers to block 1.

Keep everything else, including `aws_lb_listener "http"` (lines 22-31): it needs no certificate, and without it the URL does not connect.

**To restore HTTPS later:**

1. Get a certificate for `balerica-aisecops.com` with status Issued in `eu-west-1`.
2. Add a 443 ingress rule to `app1-sg02-LB01` in `6-SG01-All.tf` (it allows port 80 only).
3. Add the two blocks above back to `10-LoadBalancer.tf`.

**Test HTTP:** open `http://` followed by the `lb_dns_name` output (`terraform output lb_dns_name`, or the end of the Terraform Apply step in GitHub Actions).

## Step 11: auto scaling group

| Setting | Value |
|---|---|
| Name | prefix `app1-auto-scaling-group-` |
| Capacity | min 3, desired 6, max 15 |
| Subnets | the 3 private subnets; outbound traffic (including `yum`) goes through the NAT gateway |
| Launch template | `app1_LT`, version `$Latest` |
| Health check | `ELB`, 300 second grace period |
| Lifecycle hooks | launch: 60 seconds; terminate: 300 seconds; both default to `CONTINUE` |
| Scaling policy | `app1-cpu-target`: average CPU 75%, 120 second instance warmup |
| Instance tags | `Name=app1-instance`, `Environment=Production` |

**Check it after an apply:**

```bash
aws autoscaling describe-auto-scaling-groups --region eu-west-1 \
  --query 'AutoScalingGroups[].{name:AutoScalingGroupName,desired:DesiredCapacity,instances:Instances[].[InstanceId,LifecycleState,HealthStatus]}'

aws elbv2 describe-target-health --region eu-west-1 --target-group-arn "$(aws elbv2 describe-target-groups \
  --region eu-west-1 --names app1-target-group --query 'TargetGroups[0].TargetGroupArn' --output text)"
```

On 2026-12-28, after the `2cb9890` apply, all 6 targets were `healthy` and the load balancer URL returned HTTP 200.

**Things to know:**

- With little CPU load, the scaling policy can reduce the group toward 3. The next apply sets it back to 6, because `desired_capacity` is set in the file.
- The lifecycle hooks do not protect instances from scale-in, despite the comments in the file. They pause launch or termination until the timeout, since nothing here completes them earlier. `initial_lifecycle_hook` only takes effect when the group is created.
- The target group is attached twice: `target_group_arns` on the group and `aws_autoscaling_attachment`. The AWS provider docs say to use only one. Keep `target_group_arns` and remove the attachment resource, then check the plan and target health, as removing it may detach the group until the next apply.
- A new launch template version does not replace running instances. Only instances launched afterwards use it.

## Step 12: WAF (not built yet)

`12-WAF.tf` was added in `a3ca9c1` (moved from `class5/13-WAF.tf`). It contains only a newline, so no web ACL exists from this configuration and the load balancer has no WAF protection.

When the file is filled in:

- A web ACL for an ALB uses `scope = "REGIONAL"` and must be in the same region as the load balancer (`eu-west-1`).
- It protects nothing until an `aws_wafv2_web_acl_association` links it to `aws_lb.app1_alb.arn`.
- Test it with web requests to the load balancer URL ([Step 10](#step-10-certificate-blocks-to-delete)).

## Past fix: missing public key in CI

**Symptom:** `terraform validate` failed in GitHub Actions:

```
Invalid value for "path" parameter: no file exists at "/home/runner/.ssh/MyLinuxBox.pub"
```

**Cause:** `7-keypair.tf` read the key from `~/.ssh`, which does not have that file on the runner (or on the Mac at the time).

**Fix** (committed in `b54833c`, applied successfully by CI):

Run these from the repo root. Use the bash commands on macOS or Linux, and the PowerShell commands on Windows.

> If `keys/MyLinuxBox.pub` is already in the repo, a new key replaces it. Only do steps 1-3 if you mean to change the key.

1. Generate a key pair.

   macOS / Linux (bash):
   ```bash
   mkdir -p ~/.ssh
   ssh-keygen -t ed25519 -f ~/.ssh/MyLinuxBox -C MyLinuxBox
   ```
   Windows (PowerShell):
   ```powershell
   New-Item -ItemType Directory -Force "$HOME\.ssh"
   ssh-keygen -t ed25519 -f "$HOME\.ssh\MyLinuxBox" -C MyLinuxBox
   ```
2. Set or change the passphrase.

   macOS / Linux (bash):
   ```bash
   ssh-keygen -p -f ~/.ssh/MyLinuxBox
   ```
   Windows (PowerShell):
   ```powershell
   ssh-keygen -p -f "$HOME\.ssh\MyLinuxBox"
   ```
3. Copy the **public** key into the repo.

   macOS / Linux (bash):
   ```bash
   mkdir -p keys
   cp ~/.ssh/MyLinuxBox.pub keys/MyLinuxBox.pub
   ```
   Windows (PowerShell):
   ```powershell
   New-Item -ItemType Directory -Force keys
   Copy-Item "$HOME\.ssh\MyLinuxBox.pub" keys\MyLinuxBox.pub
   ```
4. In `7-keypair.tf`, use (same on every OS):
   ```hcl
   public_key = file("${path.module}/keys/MyLinuxBox.pub")
   ```
5. Validate (same commands in bash and PowerShell):
   ```bash
   terraform init
   terraform validate
   ```

Never commit the private key `~/.ssh/MyLinuxBox`.

## Deploy

Check locally first:

```bash
terraform fmt -check -recursive
terraform init
terraform validate
terraform plan
```

`terraform init` creates `.terraform/`. Do not commit it; the repo had no root `.gitignore` when this was written.

Then commit on a branch:

```bash
git switch -c <branch-name>
git add <changed files>
git commit -m "<what changed>"
git push -u origin <branch-name>
```

> **Warning:** merging or pushing to `main` runs plan **and apply** with no approval step in the workflow file. Pushes that change only Markdown files or `docs.yml` do not trigger it.

## Teardown

GitHub > Actions > **Terraform Destroy** > Run workflow > type `DESTROY`. This destroys everything in the root state.

## Troubleshooting

| Error | Fix |
|---|---|
| `Missing required provider` | Run `terraform init` |
| `no file exists at .../MyLinuxBox.pub` | Confirm `keys/MyLinuxBox.pub` is committed and `7-keypair.tf` uses `path.module` |
| `No certificate for domain ... found in this region`, on plan | Request or import a certificate for `balerica-aisecops.com` in `eu-west-1` and wait for status Issued |
| Load balancer URL does not connect | Use `http://`, and confirm `aws_lb_listener.http` is in `10-LoadBalancer.tf` |
| HTTPS times out, after restoring the HTTPS listener | Allow 443 in `app1-sg02-LB01` |
| HTTP returns 503 | No healthy targets; check target health ([Step 11](#step-11-auto-scaling-group)) and that user data started `httpd` |
| `InvalidKeyPair.Duplicate` on apply | A `MyLinuxBox` key pair already exists in `eu-west-1`; import or rename |

## Open items

- `12-WAF.tf` is empty; the WAF still has to be written ([Step 12](#step-12-waf-not-built-yet)).
- SSH (22) and RDP (3389) are open to `0.0.0.0/0` in `app1-sg01-servers`.
- The NAT gateway, Elastic IP, load balancer and EC2 instances (3 to 15) cost money while they exist.
- The workflows use `terraform_version: latest` with the old AWS 3.x provider, so a new Terraform release can change behavior. Consider pinning.
- `mcp/ca.key`, `mcp/server.key` and `yaml/gcp-key.json` are tracked by git. If they are real credentials, rotate them.
