# ECS SQS-Based Zero-Task Autoscaler

## Overview

This Terraform module implements intelligent cost optimization for AWS ECS services by automatically scaling tasks to zero when no work is pending. It monitors an SQS queue and dynamically adjusts ECS task counts based on message availability, potentially reducing compute costs by 70-90% for workloads with variable demand.

### Key Features

- **Automatic Scale-Down**: CloudWatch alarm triggers task shutdown when SQS queue is empty
- **Automatic Scale-Up**: EventBridge scheduler periodically checks queue and starts tasks when messages are available
- **Cost Optimization**: Zero running costs during idle periods
- **Observability**: Comprehensive CloudWatch metrics and logging for CPU, memory, and network utilization
- **Zero-Impact Design**: No changes required to application code
- **Multi-Environment Support**: Terraform workspaces enable managing multiple ECS services

### Use Cases

Ideal for:
- Batch processing workloads with variable job arrival rates
- Event-driven microservices with intermittent traffic
- ETL pipelines triggered by external events
- Development/staging environments with non-continuous usage
- Any SQS-driven ECS workload where idle time exceeds active time

---

## Architecture

```
┌─────────────┐
│ SQS Queue   │
│ (Messages)  │
└──────┬──────┘
       │
       ├─────────────────────────────────┐
       │                                 │
       ▼                                 ▼
┌──────────────────┐           ┌──────────────────┐
│ EventBridge      │           │ CloudWatch       │
│ Scheduler        │           │ Alarm            │
│ (every 1 min)    │           │ (Messages = 0)   │
└────────┬─────────┘           └────────┬─────────┘
         │                              │
         │ Invokes                      │ Triggers
         ▼                              ▼
    ┌────────────┐              ┌────────────┐
    │ Start      │              │ Stop       │
    │ Lambda     │              │ Lambda     │
    └─────┬──────┘              └─────┬──────┘
          │                           │
          │ Sets desiredCount=1       │ Sets desiredCount=0
          │                           │
          └──────────┬────────────────┘
                     ▼
              ┌─────────────┐
              │ ECS Service │
              │ (Tasks)     │
              └─────────────┘
```

### Component Responsibilities

| Component | Purpose | Trigger |
|-----------|---------|---------|
| **Start Lambda** | Checks SQS queue every minute; scales ECS service to 1 task if messages exist and service is at 0 | EventBridge Scheduler (rate: 1 minute) |
| **Stop Lambda** | Monitors metrics and scales ECS service to 0 tasks when queue is empty | CloudWatch Alarm (ApproximateNumberOfMessagesVisible ≤ 0) |
| **CloudWatch Alarm** | Detects empty queue state | SQS Queue Metrics |
| **EventBridge Scheduler** | Periodic health check and recovery mechanism | Time-based (cron) |

### Design Decisions

1. **Why both EventBridge and CloudWatch?**
   - EventBridge ensures proactive recovery if tasks fail or are manually stopped
   - CloudWatch Alarm provides instant reaction to empty queue (sub-minute latency)
   - Dual mechanism prevents stuck states in either scaling direction

2. **Why 1-minute polling interval?**
   - Balances responsiveness with Lambda invocation costs
   - Typical SQS workloads tolerate 1-minute startup latency
   - Adjustable in `schedule_to_start_lambda.tf` if needed

3. **Why scale to 1, not N?**
   - ECS service autoscaling handles horizontal scaling beyond 1 task
   - This module focuses on the 0→1 and 1→0 transitions
   - Integrate with ECS Service Auto Scaling for N>1 scenarios

---

## Prerequisites

### Required Tools

- **Terraform** >= 1.5.0 ([download](https://www.terraform.io/downloads))
- **Python** >= 3.12 (for Lambda functions)
- **AWS CLI** >= 2.x ([installation guide](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html))
- **zip** utility (for packaging Lambda functions)

### AWS Resources (Must Exist)

Before deploying, ensure these resources are created:

1. **ECS Cluster**: Target cluster for the service
2. **ECS Service**: The service to auto-scale (must use FARGATE or EC2 launch type)
3. **SQS Queue**: The queue that drives scaling decisions
4. **IAM Role**: Execution role with required permissions (see below)
5. **S3 Bucket**: For Terraform state storage

### Required IAM Permissions

The IAM role specified in `iam_role_arn` must have:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "ECSPermissions",
      "Effect": "Allow",
      "Action": [
        "ecs:DescribeServices",
        "ecs:UpdateService",
        "ecs:DescribeClusters"
      ],
      "Resource": "*"
    },
    {
      "Sid": "SQSPermissions",
      "Effect": "Allow",
      "Action": [
        "sqs:GetQueueAttributes",
        "sqs:GetQueueUrl"
      ],
      "Resource": "*"
    },
    {
      "Sid": "CloudWatchPermissions",
      "Effect": "Allow",
      "Action": [
        "cloudwatch:GetMetricStatistics",
        "cloudwatch:PutMetricData"
      ],
      "Resource": "*"
    },
    {
      "Sid": "LambdaLogging",
      "Effect": "Allow",
      "Action": [
        "logs:CreateLogGroup",
        "logs:CreateLogStream",
        "logs:PutLogEvents"
      ],
      "Resource": "arn:aws:logs:*:*:*"
    }
  ]
}
```

**Note**: The `update_iam_role.py` script automatically appends Lambda ARNs to an existing inline policy named with `Sid: "UpdateHereOnly"`.

### AWS Credentials Setup

Configure AWS credentials using one of these methods:

#### Option 1: AWS CLI Configuration
```bash
aws configure --profile ecs-automation-profile-prod
# Enter AWS Access Key ID, Secret Access Key, region (us-west-2), and output format
```

#### Option 2: Environment Variables
```bash
export AWS_ACCESS_KEY_ID="your-access-key"
export AWS_SECRET_ACCESS_KEY="your-secret-key"
export AWS_DEFAULT_REGION="us-west-2"
```

#### Option 3: IAM Instance Profile
If running from EC2/Jenkins on AWS, attach an IAM role with the above permissions.

---

## Quick Start

### 1. Clone and Navigate
```bash
git clone git@github.com:company-b/devops-terraform.git
cd terraform-ecs-sqs-autoscaler
```

### 2. Package Lambda Functions
```bash
# Package start Lambda
zip start_ecs.zip start_ecs.py

# Package stop Lambda
zip stop_ecs.zip stop_ecs.py
```

### 3. Configure Variables

Edit `config.auto.tfvars`:

```terraform
# AWS Configuration
region = "us-west-2"

# ECS Configuration
cluster_name = "service-x-cluster"
ecs_Name     = "my-service-name"

# SQS Configuration
sqs_url = "https://sqs.us-west-2.amazonaws.com/123456789012/my-queue"

# IAM Configuration
iam_role_arn = "arn:aws:iam::123456789012:role/ecs_update_sns_cloud_watch_production"

# Tags
tag_environment = "Production"
tag_system      = "Service-X"
tag_owner       = "User-1"
cost_app        = "ServiceX-Prod"
tag_company     = "Company-B"
```

### 4. Initialize Terraform
```bash
terraform init
```

### 5. Create Workspace (One per ECS Service)
```bash
terraform workspace new my-service-name
# Or select existing: terraform workspace select my-service-name
```

### 6. Plan and Apply
```bash
# Review changes
terraform plan

# Apply if plan looks correct
terraform apply
```

### 7. Update IAM Role (Post-Deployment)
```bash
python update_iam_role.py \
  "arn:aws:iam::123456789012:role/ecs_update_sns_cloud_watch_production" \
  "ecs_update_sns_cloud_watch_production_policy" \
  "$(terraform output -raw ecs_service_arn)" \
  "$(terraform output -raw sqs_queue_arn)" \
  "$(terraform output -raw lambda_function_arn)"
```

---

## Configuration Reference

### Variable Descriptions

| Variable | Type | Required | Description | Example |
|----------|------|----------|-------------|---------|
| `region` | string | Yes | AWS region | `us-west-2` |
| `cluster_name` | string | Yes | ECS cluster name | `service-x-cluster` |
| `ecs_Name` | string | Yes | ECS service name | `my-processing-service` |
| `sqs_url` | string | Yes | Full SQS queue URL | `https://sqs.us-west-2.amazonaws.com/123456789012/my-queue` |
| `iam_role_arn` | string | Yes | IAM role ARN for Lambda execution | `arn:aws:iam::123456789012:role/lambda-exec-role` |
| `tag_environment` | string | Yes | Environment tag | `Production`, `Staging`, `Dev` |
| `tag_system` | string | Yes | System/application identifier | `Service-X` |
| `tag_owner` | string | Yes | Team or individual owner | `User-1` |
| `cost_app` | string | Yes | Cost allocation identifier | `ServiceX-Prod` |
| `tag_company` | string | Yes | Company/business unit tag | `Company-B` |

### Customizing Behavior

#### Adjust Polling Frequency
Edit `schedule_to_start_lambda.tf`:
```terraform
schedule_expression = "rate(5 minutes)"  # Change from 1 minute to 5 minutes
```

#### Adjust Alarm Threshold
Edit `cloud_watch_to_stop.tf`:
```terraform
threshold = 5  # Only stop if fewer than 5 messages (default: 0)
```

#### Adjust Start Lambda Retry Logic
Edit `start_ecs.py`:
```python
for i in range(4):  # Check queue 4 times over 45 seconds
    # ... logic ...
    if i < 3:
        time.sleep(15)  # Wait 15 seconds between checks
```

#### Change Time Zone
Edit `schedule_to_start_lambda.tf`:
```terraform
schedule_expression_timezone = "America/New_York"  # Change from Asia/Dhaka
```

---

## Deployment

### Manual Deployment (Terraform CLI)

**Step-by-step process:**

1. **Prepare Lambda packages**
   ```bash
   zip start_ecs.zip start_ecs.py
   zip stop_ecs.zip stop_ecs.py
   ```

2. **Initialize backend**
   ```bash
   terraform init
   ```

3. **Select/create workspace**
   ```bash
   terraform workspace select -or-create my-service-name
   ```

4. **Validate configuration**
   ```bash
   terraform validate
   ```

5. **Review plan**
   ```bash
   terraform plan -var-file=config.auto.tfvars
   ```

6. **Apply changes**
   ```bash
   terraform apply -var-file=config.auto.tfvars
   ```

7. **Update IAM permissions**
   ```bash
   python update_iam_role.py \
     $(terraform output -raw iam_role_arn) \
     "ecs_update_sns_cloud_watch_production_policy" \
     $(terraform output -raw ecs_service_arn) \
     $(terraform output -raw sqs_queue_arn) \
     $(terraform output -raw lambda_function_arn)
   ```

8. **Verify deployment**
   ```bash
   # Check Lambda functions
   aws lambda list-functions --query 'Functions[?contains(FunctionName, `my-service-name`)]'
   
   # Check CloudWatch alarm
   aws cloudwatch describe-alarms --alarm-name-prefix my-service-name
   
   # Check EventBridge schedule
   aws scheduler list-schedules --query 'Schedules[?contains(Name, `my-service-name`)]'
   ```

### Jenkins Pipeline Deployment

The included `zero-task-prod.gvy` pipeline automates deployment via Jenkins.

**Prerequisites:**
- Jenkins with Pipeline plugin
- Jenkins credentials:
  - `aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee`: Git SSH key
  - `terraform-iam-user`: AWS access credentials
- Git repository access to `git@github.com:company-b/devops-terraform.git`

**Pipeline Parameters:**

| Parameter | Description | Example |
|-----------|-------------|---------|
| `ecs_cluster_name` | ECS cluster name | `service-x-cluster` |
| `ecs_service_name` | ECS service name | `my-service` |
| `sqs_url` | SQS queue URL | `https://sqs...` |
| `iam_role_arn` | Lambda execution role | `arn:aws:iam::...` |
| `iam_role_policyname` | Inline policy name | `ecs_update_sns_...` |
| `my_environment` | Environment tag | `Production` |
| `my_system` | System tag | `Service-X` |
| `my_owner` | Owner tag | `User-1` |
| `my_cost_app` | Cost app tag | `ServiceX-Prod` |
| `my_company` | Company tag | `Company-B` |

**Execution Flow:**
1. Git checkout from main branch
2. Terraform init and validate
3. Workspace selection (creates if doesn't exist)
4. Terraform plan (requires manual approval)
5. Terraform apply
6. IAM role update with new Lambda ARNs
7. Output ARNs for verification

**To run:**
1. Create new Pipeline job in Jenkins
2. Configure Pipeline script from SCM
3. Point to `zero-task-prod.gvy`
4. Fill in parameters
5. Build with Parameters

---

## How It Works

### Startup Flow (Scale 0 → 1)

1. **EventBridge Scheduler** triggers `start_ecs` Lambda every 1 minute
2. **Start Lambda** executes:
   ```python
   # Checks SQS queue 4 times over 45 seconds
   for i in range(4):
       num_messages = sqs_client.get_queue_attributes(...)
       active_task_count = ecs_client.describe_services(...)
       
       if num_messages > 0 and active_task_count == 0:
           ecs_client.update_service(desiredCount=1)
           print("ECS service started with 1 task")
   ```
3. **ECS Service** launches 1 task
4. **Task** begins consuming SQS messages

**Key Points:**
- Only scales up if `desiredCount == 0` (prevents interference with ECS autoscaling)
- Checks queue 4 times to avoid false positives from message visibility timeout
- 15-second intervals allow time for in-flight message processing

### Shutdown Flow (Scale 1 → 0)

1. **CloudWatch Alarm** monitors `ApproximateNumberOfMessagesVisible` metric
2. When queue is empty for evaluation period (30 seconds):
   - Alarm state changes to `ALARM`
   - CloudWatch invokes `stop_ecs` Lambda
3. **Stop Lambda** executes:
   ```python
   num_messages = sqs_client.get_queue_attributes(...)
   active_task_count = ecs_client.describe_services(...)
   cpu_utilization = cloudwatch.get_metric_statistics(...)
   
   if num_messages == 0 and active_task_count > 0:
       ecs_client.update_service(desiredCount=0)
       logger.info(f"Shutdown complete. CPU: {cpu_utilization}%, Memory: {memory}%")
   ```
4. **ECS Service** stops all tasks
5. **Metrics** logged for cost and performance analysis

**Key Points:**
- Collects CPU, memory, and network metrics before shutdown (useful for right-sizing)
- Only shuts down if both queue is empty AND tasks are running
- Alarm uses `treat_missing_data = "notBreaching"` to avoid false shutdowns during metric gaps

### State Transitions

```
           ┌─────────────┐
           │   STOPPED   │
           │ (tasks = 0) │
           └──────┬──────┘
                  │
    ┌─────────────┴─────────────┐
    │ EventBridge triggers      │
    │ Messages > 0 detected     │
    └─────────────┬─────────────┘
                  ▼
           ┌─────────────┐
           │   RUNNING   │
           │ (tasks ≥ 1) │
           └──────┬──────┘
                  │
    ┌─────────────┴─────────────┐
    │ CloudWatch alarm triggers │
    │ Messages = 0 for 30s      │
    └─────────────┬─────────────┘
                  ▼
           ┌─────────────┐
           │   STOPPED   │
           └─────────────┘
```

---

## Repository Structure

```
terraform-ecs-sqs-autoscaler/
├── README.md                          # This file
├── backend.tf                         # S3 backend configuration
├── main.tf                            # Provider and data sources
├── variable.tf                        # Input variable definitions
├── config.auto.tfvars                 # Configuration values (customize this)
│
├── lambda_to_start.tf                 # Start Lambda function resource
├── lambda_to_stop.tf                  # Stop Lambda function resource
├── start_ecs.py                       # Start Lambda handler
├── stop_ecs.py                        # Stop Lambda handler
│
├── cloud_watch_to_stop.tf             # CloudWatch alarm for shutdown
├── schedule_to_start_lambda.tf        # EventBridge schedule for startup
│
├── update_iam_role.py                 # IAM policy updater script
└── zero-task-prod.gvy                 # Jenkins pipeline definition
```

### Key Files Explained

| File | Purpose | Modify? |
|------|---------|---------|
| `config.auto.tfvars` | Environment-specific configuration | **YES** - Set your values here |
| `backend.tf` | Terraform state storage location | **YES** - Update S3 bucket name |
| `start_ecs.py` | Lambda function logic for scale-up | Rarely (tuning only) |
| `stop_ecs.py` | Lambda function logic for scale-down | Rarely (tuning only) |
| `schedule_to_start_lambda.tf` | Polling frequency configuration | Sometimes (change schedule) |
| `cloud_watch_to_stop.tf` | Alarm threshold configuration | Sometimes (change threshold) |
| `update_iam_role.py` | Post-deployment IAM updater | No (run as-is) |
| `zero-task-prod.gvy` | Jenkins CI/CD automation | Sometimes (customize pipeline) |

---

## Operational Tasks

### Monitoring

#### Check Current State
```bash
# Get ECS service status
aws ecs describe-services \
  --cluster service-x-cluster \
  --services my-service \
  --query 'services[0].[desiredCount,runningCount]'

# Check SQS queue depth
aws sqs get-queue-attributes \
  --queue-url https://sqs.us-west-2.amazonaws.com/123456789012/my-queue \
  --attribute-names ApproximateNumberOfMessages

# Check CloudWatch alarm state
aws cloudwatch describe-alarms \
  --alarm-names my-service-ecs-alarm-to-STOP \
  --query 'MetricAlarms[0].StateValue'
```

#### View Lambda Logs
```bash
# Start Lambda logs
aws logs tail /aws/lambda/my-service-or-ecs-START --follow

# Stop Lambda logs
aws logs tail /aws/lambda/my-service-or-ecs-STOP --follow

# Filter for specific events
aws logs filter-log-events \
  --log-group-name /aws/lambda/my-service-or-ecs-START \
  --filter-pattern "ECS" \
  --start-time $(date -d '1 hour ago' +%s)000
```

#### CloudWatch Metrics Dashboard

Create a custom dashboard to monitor:
- `AWS/SQS` → `ApproximateNumberOfMessagesVisible`
- `AWS/ECS` → `CPUUtilization`, `MemoryUtilization`
- `AWS/Lambda` → `Invocations`, `Errors`, `Duration`

```bash
# Create dashboard (example)
aws cloudwatch put-dashboard \
  --dashboard-name ECS-Autoscaler-my-service \
  --dashboard-body file://dashboard.json
```

### Troubleshooting

#### Service Not Starting Despite Messages in Queue

**Symptoms:**
- SQS has messages
- ECS service remains at `desiredCount=0`
- Start Lambda logs show invocations

**Diagnosis:**
```bash
# Check Lambda execution logs
aws logs tail /aws/lambda/my-service-or-ecs-START --since 5m

# Check for IAM permission errors
aws logs filter-log-events \
  --log-group-name /aws/lambda/my-service-or-ecs-START \
  --filter-pattern "AccessDenied"

# Verify ECS service exists
aws ecs describe-services \
  --cluster service-x-cluster \
  --services my-service
```

**Solutions:**
1. Verify IAM role has `ecs:UpdateService` permission
2. Check Lambda environment variables are correct
3. Ensure service name matches exactly (case-sensitive)
4. Review Lambda timeout (may be too short)

#### Service Not Stopping Despite Empty Queue

**Symptoms:**
- SQS queue is empty
- ECS tasks continue running
- CloudWatch alarm shows `OK` state (not `ALARM`)

**Diagnosis:**
```bash
# Check alarm state
aws cloudwatch describe-alarms --alarm-names my-service-ecs-alarm-to-STOP

# Check alarm history
aws cloudwatch describe-alarm-history \
  --alarm-name my-service-ecs-alarm-to-STOP \
  --max-records 5

# Verify Lambda permission
aws lambda get-policy --function-name my-service-or-ecs-STOP
```

**Solutions:**
1. Check alarm evaluation period (default: 30 seconds)
2. Verify Lambda permission from CloudWatch exists
3. Check if messages are in-flight (visibility timeout not expired)
4. Review stop Lambda logs for errors

#### Lambda Function Throttling

**Symptoms:**
- Intermittent scaling failures
- Lambda logs show `Rate exceeded` errors

**Solutions:**
```bash
# Increase Lambda reserved concurrency
aws lambda put-function-concurrency \
  --function-name my-service-or-ecs-START \
  --reserved-concurrent-executions 5

# Monitor throttles
aws cloudwatch get-metric-statistics \
  --namespace AWS/Lambda \
  --metric-name Throttles \
  --dimensions Name=FunctionName,Value=my-service-or-ecs-START \
  --start-time $(date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 300 \
  --statistics Sum
```

#### Terraform State Lock

**Symptoms:**
- `terraform apply` hangs with message "Acquiring state lock..."

**Solutions:**
```bash
# List existing locks
aws dynamodb scan --table-name terraform-state-lock

# Force unlock (use carefully!)
terraform force-unlock <LOCK_ID>
```

### Manual Override

#### Temporarily Disable Auto-Scaling

**Option 1: Disable EventBridge Schedule**
```bash
aws scheduler update-schedule \
  --name my-service-schedule-start \
  --state DISABLED
```

**Option 2: Disable CloudWatch Alarm**
```bash
aws cloudwatch disable-alarm-actions \
  --alarm-names my-service-ecs-alarm-to-STOP
```

**Re-enable later:**
```bash
aws scheduler update-schedule --name my-service-schedule-start --state ENABLED
aws cloudwatch enable-alarm-actions --alarm-names my-service-ecs-alarm-to-STOP
```

#### Force Start/Stop

```bash
# Manually start service
aws ecs update-service \
  --cluster service-x-cluster \
  --service my-service \
  --desired-count 1

# Manually stop service
aws ecs update-service \
  --cluster service-x-cluster \
  --service my-service \
  --desired-count 0
```

**Note:** Automation will take over at next evaluation period unless disabled.

---

## Making Changes

### Development Workflow

1. **Create Feature Branch**
   ```bash
   git checkout -b feature/adjust-polling-interval
   ```

2. **Make Changes**
   - Edit Terraform files, Python scripts, or configuration
   - Test locally using `terraform plan`

3. **Test in Non-Production**
   ```bash
   # Create test workspace
   terraform workspace new test-my-service
   
   # Apply to test environment
   terraform apply -var-file=test.tfvars
   
   # Monitor behavior
   aws logs tail /aws/lambda/test-my-service-or-ecs-START --follow
   ```

4. **Validate Changes**
   ```bash
   terraform fmt -check
   terraform validate
   ```

5. **Create Pull Request**
   - Document changes in PR description
   - Include test results and monitoring screenshots
   - Request review from infrastructure team

6. **Deploy to Production**
   - Merge to main branch
   - Run Jenkins pipeline or manual deployment
   - Monitor CloudWatch alarms and Lambda logs for 24 hours

### Common Modifications

#### Add New ECS Service

```bash
# Create new workspace
terraform workspace new new-service-name

# Update config.auto.tfvars with new service details
terraform plan
terraform apply

# Update IAM permissions
python update_iam_role.py <iam_role_arn> <policy_name> ...
```

#### Update Lambda Runtime

Edit `lambda_to_start.tf` and `lambda_to_stop.tf`:
```terraform
runtime = "python3.13"  # Update from 3.12
```

Then:
```bash
terraform plan
terraform apply
```

#### Change AWS Region

1. Update `config.auto.tfvars`:
   ```terraform
   region = "eu-west-1"
   ```

2. Update `backend.tf`:
   ```terraform
   region = "eu-west-1"
   ```

3. Reinitialize:
   ```bash
   terraform init -migrate-state
   terraform plan
   terraform apply
   ```

### Testing Lambda Functions Locally

```bash
# Install dependencies
pip install boto3

# Set environment variables
export queue_url="https://sqs.us-west-2.amazonaws.com/123456789012/my-queue"
export service_name="my-service"
export cluster_name="service-x-cluster"

# Test start function
python -c "from start_ecs import lambda_handler; lambda_handler({}, None)"

# Test stop function
python -c "from stop_ecs import lambda_handler; lambda_handler({}, None)"
```

### Rollback Procedure

If deployment causes issues:

```bash
# Option 1: Revert to previous Terraform state
terraform workspace select my-service
terraform state pull > current-state.json
# ... restore previous state file ...
terraform apply

# Option 2: Use Git to revert code
git revert <commit-hash>
terraform apply

# Option 3: Manually delete resources and redeploy
terraform destroy -target=aws_lambda_function.stop_ecs
terraform apply
```

---

## Cost Considerations

### Cost Breakdown

**Monthly costs for 1 ECS service (us-west-2):**

| Service | Usage | Cost |
|---------|-------|------|
| Lambda (Start) | 43,200 invocations/month @ 128MB, 5s avg | $0.36 |
| Lambda (Stop) | ~20 invocations/month @ 128MB, 2s avg | $0.01 |
| CloudWatch Alarm | 1 alarm | $0.10 |
| EventBridge Scheduler | 43,200 invocations/month | $1.00 |
| CloudWatch Logs | 100 MB logs/month | $0.50 |
| S3 (State) | 1 KB state file | $0.00 |
| **Total Infrastructure** | | **~$2/month** |

**Savings calculation:**

Assuming:
- ECS task: 0.25 vCPU, 0.5 GB memory (Fargate)
- Cost: $0.04884/hour ($35.17/month for 24/7)
- Workload runs 20% of the time

Without autoscaler: **$35.17/month**  
With autoscaler: **$7.03 + $2 infrastructure = $9.03/month**  
**Savings: $26.14/month (74%)**

### Cost Optimization Tips

1. **Increase polling interval** (reduce Lambda invocations):
   ```terraform
   schedule_expression = "rate(5 minutes)"  # Reduces from $1.00 to $0.20/month
   ```

2. **Reduce Lambda memory** (128 MB is sufficient for this workload):
   ```terraform
   memory_size = 128  # Already optimal
   ```

3. **Adjust log retention**:
   ```terraform
   resource "aws_cloudwatch_log_group" "start_lambda_logs" {
     retention_in_days = 7  # Default is indefinite
   }
   ```

4. **Use S3 lifecycle policies** for Terraform state:
   ```terraform
   lifecycle_rule {
     enabled = true
     noncurrent_version_expiration {
       days = 90
     }
   }
   ```

---

## Security Considerations

### Best Practices Implemented

✅ **Least Privilege IAM**: Lambda roles have minimal permissions  
✅ **Encrypted State**: Terraform state in S3 with server-side encryption  
✅ **No Hardcoded Credentials**: Uses IAM roles and environment variables  
✅ **VPC Integration**: Lambdas can run in VPC if needed (configure in Terraform)  
✅ **CloudWatch Logging**: All actions logged for audit trail  

### Additional Hardening

1. **Enable VPC for Lambdas** (edit `lambda_to_start.tf`):
   ```terraform
   vpc_config {
     subnet_ids         = var.lambda_subnet_ids
     security_group_ids = var.lambda_security_groups
   }
   ```

2. **Enable AWS Config Rules**:
   - `lambda-function-public-access-prohibited`
   - `cloudwatch-alarm-action-check`
   - `iam-policy-no-statements-with-admin-access`

3. **Use AWS Secrets Manager** for sensitive configs:
   ```python
   import boto3
   secrets_client = boto3.client('secretsmanager')
   secret = secrets_client.get_secret_value(SecretId='ecs-config')
   ```

4. **Enable AWS CloudTrail** for API audit logging:
   ```bash
   aws cloudtrail create-trail \
     --name ecs-autoscaler-audit \
     --s3-bucket-name my-cloudtrail-bucket
   ```

### Compliance

- **SOC 2**: CloudWatch logs provide audit trail
- **HIPAA**: Enable VPC, encryption at rest, and access logging
- **PCI DSS**: Use KMS encryption for Lambda environment variables

---

## Support and Troubleshooting

### Common Error Messages

| Error | Cause | Solution |
|-------|-------|----------|
| `AccessDeniedException` | IAM permissions missing | Run `update_iam_role.py` or manually add permissions |
| `ResourceNotFoundException` | Service/cluster not found | Verify `cluster_name` and `ecs_Name` are correct |
| `TooManyRequestsException` | Lambda throttling | Increase reserved concurrency |
| `InvalidParameterException` | Invalid desired count | Check if service has deployment in progress |
| `Error acquiring state lock` | Concurrent Terraform runs | Wait or force-unlock |

### Logging and Debugging

**Enable debug logging in Lambda:**

Edit `start_ecs.py` or `stop_ecs.py`:
```python
import logging
logger = logging.getLogger()
logger.setLevel(logging.DEBUG)  # Change from INFO
```

**Increase Lambda timeout for debugging:**
```terraform
timeout = 60  # Increase from 30 seconds
```

**Test Lambda functions via AWS Console:**
1. Navigate to Lambda → Functions → `my-service-or-ecs-START`
2. Click "Test" tab
3. Create test event: `{}`
4. Click "Test" button
5. Review execution results and logs

### Getting Help

- **Internal Documentation**: [Your company wiki/Confluence]
- **AWS Support**: [AWS Support Center](https://console.aws.amazon.com/support/)
- **Terraform Registry**: [AWS Provider Docs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs)
- **On-Call**: Contact DevOps team via [Slack channel/PagerDuty]

---

## Appendix

### Terraform Outputs

After successful deployment, Terraform provides:

```bash
terraform output
```

```
cloud_watch_alarm_arn = "arn:aws:cloudwatch:us-west-2:123456789012:alarm:my-service-ecs-alarm-to-STOP"
ecs_service_arn = "arn:aws:ecs:us-west-2:123456789012:service/service-x-cluster/my-service"
lambda_function_arn = "arn:aws:lambda:us-west-2:123456789012:function:my-service-or-ecs-START"
lambda_function_stop_arn = "arn:aws:lambda:us-west-2:123456789012:function:my-service-or-ecs-STOP"
sqs_queue_arn = "arn:aws:sqs:us-west-2:123456789012:my-queue"
```

### Terraform Workspaces

List workspaces:
```bash
terraform workspace list
```

Switch workspace:
```bash
terraform workspace select my-service
```

Delete workspace:
```bash
terraform workspace select default
terraform workspace delete my-service
```

### Python Dependencies

Lambda functions use only AWS SDK (boto3), which is included in the Lambda runtime. No additional packages required.

If you need to add dependencies:
```bash
pip install -t package/ boto3
cd package && zip -r ../start_ecs.zip .
cd .. && zip -g start_ecs.zip start_ecs.py
```

### Useful AWS CLI Commands

```bash
# List all ECS services in cluster
aws ecs list-services --cluster service-x-cluster

# Describe ECS service details
aws ecs describe-services --cluster service-x-cluster --services my-service

# List Lambda functions
aws lambda list-functions --query 'Functions[?contains(FunctionName,`ecs`)].[FunctionName,Runtime,Timeout]'

# List CloudWatch alarms
aws cloudwatch describe-alarms --query 'MetricAlarms[?contains(AlarmName,`ecs`)].[AlarmName,StateValue]'

# List EventBridge schedules
aws scheduler list-schedules --group-name default

# Get SQS queue attributes
aws sqs get-queue-attributes --queue-url <URL> --attribute-names All
```

---

## Changelog

### Version 1.0.0 (Initial Release)
- Terraform module for ECS zero-task autoscaling
- Start/stop Lambda functions
- CloudWatch alarm integration
- EventBridge scheduler integration
- Jenkins pipeline automation
- IAM role updater script

---

## 🧑‍💻 Author

*Md. Sarowar Alam*  
Lead DevOps Engineer, Hogarth Worldwide  
📧 Email: sarowar@hotmail.com  
🔗 LinkedIn: https://www.linkedin.com/in/sarowar/

---
