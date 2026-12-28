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
| 10 | Load balancer | `10-LoadBalancer.tf` | Public ALB `app1-load-balancer` in the 3 public subnets, **no listeners**; output `lb_dns_name` | `a4f09bc`, `2a4c792` |
| 11 | Auto scaling group | `11-AutoScalingGroup.tf` | ASG across the 3 private subnets (min 3, desired 6, max 15), registered with `app1_tg`; CPU target tracking at 75% | `776976f` (as `10-AutoScalingGroup.tf`) |

Instances come from the auto scaling group (step 11), which uses the launch template from step 8. The load balancer still has **no listeners**, so the web page cannot be reached through it.

Last CI apply: `776976f` on 2026-12-28, successful, 3 resources added (group, scaling policy, target group attachment). DNS name: `app1-load-balancer-221864024.eu-west-1.elb.amazonaws.com`.

## Step 10: blocks deleted from the original

`10-LoadBalancer.tf` started as [`class5/9-LoadBalancer.tf`](https://github.com/BalericaAI/tf_demo/blob/main/class5/9-LoadBalancer.tf). Three blocks were deleted in `2a4c792`. The `aws_lb` resource and the `lb_dns_name` output remain; the only other differences are formatting.

| Deleted block | What it did |
|---|---|
| `resource "aws_lb_listener" "http"` | Listened on HTTP 80 and forwarded to `app1_tg` |
| `data "aws_acm_certificate" "cert"` | Looked up the newest issued certificate for `balerica-aisecops.com` |
| `resource "aws_lb_listener" "https"` | Listened on HTTPS 443 with that certificate (policy `ELBSecurityPolicy-2016-08`) and forwarded to `app1_tg` |

**Why:** the CI plan for `a4f09bc` failed with `No certificate for domain "balerica-aisecops.com" found in this region`.

**Effect:** the load balancer exists but accepts no HTTP or HTTPS connections, and nothing links it to the target group. The HTTP listener did not need the certificate, so it can be restored on its own.

**To restore HTTP**, add this to `10-LoadBalancer.tf`:

```hcl
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app1_alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app1_tg.arn
  }
}
```

**To restore HTTPS:**

1. Get a certificate for `balerica-aisecops.com` with status Issued in `eu-west-1`.
2. Add a 443 ingress rule to `app1-sg02-LB01` in `6-SG01-All.tf` (it allows port 80 only).
3. Copy the `data` block and the `https` listener back from the original.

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

On 2026-12-28, after the apply, all 6 instances were `InService` and `Healthy` in the group. The target group reported them `unused` (`Target.NotInUse`), which is expected until a listener forwards to it.

**Things to know:**

- With little CPU load, the scaling policy can reduce the group toward 3. The next apply sets it back to 6, because `desired_capacity` is set in the file.
- The lifecycle hooks do not protect instances from scale-in, despite the comments in the file. They pause launch or termination until the timeout, since nothing here completes them earlier. `initial_lifecycle_hook` only takes effect when the group is created.
- The target group is attached twice: `target_group_arns` on the group and `aws_autoscaling_attachment`. The AWS provider docs say to use only one. Keep `target_group_arns` and remove the attachment resource, then check the plan and target health, as removing it may detach the group until the next apply.
- A new launch template version does not replace running instances. Only instances launched afterwards use it.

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
| Load balancer URL does not connect | No listeners are defined; see [Step 10](#step-10-blocks-deleted-from-the-original) |
| HTTPS times out, after restoring the listener | Allow 443 in `app1-sg02-LB01` |
| HTTP returns 503, after restoring the listener | No healthy targets; check target health ([Step 11](#step-11-auto-scaling-group)) and that user data started `httpd` |
| `InvalidKeyPair.Duplicate` on apply | A `MyLinuxBox` key pair already exists in `eu-west-1`; import or rename |

## Open items

- SSH (22) and RDP (3389) are open to `0.0.0.0/0` in `app1-sg01-servers`.
- The NAT gateway, Elastic IP, load balancer and EC2 instances (3 to 15) cost money while they exist.
- The workflows use `terraform_version: latest` with the old AWS 3.x provider, so a new Terraform release can change behavior. Consider pinning.
- `mcp/ca.key`, `mcp/server.key` and `yaml/gcp-key.json` are tracked by git. If they are real credentials, rotate them.
