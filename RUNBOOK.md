# Runbook: app1 AWS infrastructure

Covers the root Terraform configuration only, not `class5/`, `iac/`, `mcp/` or `yaml/`.
Written 2026-12-27. Steps 1-8 are reconstructed from git history and the `.tf` files. Step 9 records the key pair fix.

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

Step 8 creates a launch template only. **No EC2 instance, auto scaling group or load balancer is created by the root configuration.**

## Step 9: fix the missing public key in CI

**Symptom:** `terraform validate` failed in GitHub Actions:

```
Invalid value for "path" parameter: no file exists at "/home/runner/.ssh/MyLinuxBox.pub"
```

**Cause:** `7-keypair.tf` read the key from `~/.ssh`, which does not have that file on the runner (or on the Mac at the time).

**Fix:**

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
git switch -c fix/keypair-public-key
git add 7-keypair.tf keys/MyLinuxBox.pub RUNBOOK.md
git commit -m "Read EC2 public key from the repo and add runbook"
git push -u origin fix/keypair-public-key
```

> **Warning:** merging or pushing to `main` runs plan **and apply** with no approval step in the workflow file. Changes to Markdown files alone do not trigger it.

## Teardown

GitHub > Actions > **Terraform Destroy** > Run workflow > type `DESTROY`. This destroys everything in the root state.

## Troubleshooting

| Error | Fix |
|---|---|
| `Missing required provider` | Run `terraform init` |
| `no file exists at .../MyLinuxBox.pub` | Confirm `keys/MyLinuxBox.pub` is committed and `7-keypair.tf` uses `path.module` |
| `InvalidKeyPair.Duplicate` on apply | A `MyLinuxBox` key pair already exists in `eu-west-1`; import or rename |

## Open items

- SSH (22) and RDP (3389) are open to `0.0.0.0/0` in `app1-sg01-servers`.
- The NAT gateway and Elastic IP cost money while they exist.
- The workflows use `terraform_version: latest` with the old AWS 3.x provider, so a new Terraform release can change behavior. Consider pinning.
- `mcp/ca.key`, `mcp/server.key` and `yaml/gcp-key.json` are tracked by git. If they are real credentials, rotate them.
