# Operations Runbook

## Purpose

This runbook provides step-by-step procedures for diagnosing and resolving common operational issues with the ECS SQS-based autoscaler.

**Target Audience:** On-call engineers, SREs, DevOps teams

---

## Incident Response Matrix

| Symptom | Severity | First Response | Page |
|---------|----------|----------------|------|
| Service won't scale up (messages stuck in queue) | 🔴 P1 | [Scale-Up Failure](#scenario-1-service-wont-scale-up) | Below |
| Service won't scale down (costs increasing) | 🟡 P2 | [Scale-Down Failure](#scenario-2-service-wont-scale-down) | Below |
| Lambda errors/timeouts | 🟡 P2 | [Lambda Issues](#scenario-3-lambda-function-errors) | Below |
| CloudWatch alarm stuck in INSUFFICIENT_DATA | 🟢 P3 | [Alarm Issues](#scenario-4-cloudwatch-alarm-issues) | Below |
| Terraform deployment fails | 🟡 P2 | [Deployment Failures](#scenario-5-terraform-deployment-failures) | Below |

---

## Prerequisites

Before starting troubleshooting, ensure you have:

```bash
# AWS CLI installed and configured
aws sts get-caller-identity

# Required IAM permissions
# - ecs:Describe*, ecs:UpdateService
# - lambda:GetFunction, lambda:InvokeFunction
# - cloudwatch:DescribeAlarms, cloudwatch:GetMetricStatistics
# - sqs:GetQueueAttributes
# - logs:FilterLogEvents, logs:GetLogEvents

# Gather key information
export CLUSTER_NAME="service-x-cluster"
export SERVICE_NAME="my-service"
export REGION="us-west-2"
export SQS_URL="https://sqs.us-west-2.amazonaws.com/123456789012/my-queue"
```

---

## Scenario 1: Service Won't Scale Up

**Symptoms:**
- SQS queue has messages (>0)
- ECS service `desiredCount` remains at 0
- Messages aging in queue, consuming applications timing out

### Diagnostic Steps

#### Step 1: Verify Queue State
```bash
aws sqs get-queue-attributes \
  --queue-url "$SQS_URL" \
  --attribute-names ApproximateNumberOfMessages \
  --region "$REGION"
```

**Expected:** `ApproximateNumberOfMessages > 0`

**If 0:** No messages actually in queue → False alarm, check message producers.

#### Step 2: Check ECS Service Status
```bash
aws ecs describe-services \
  --cluster "$CLUSTER_NAME" \
  --services "$SERVICE_NAME" \
  --region "$REGION" \
  --query 'services[0].[serviceName,status,desiredCount,runningCount,deployments[0].rolloutState]'
```

**Expected:** `desiredCount=0, runningCount=0, status=ACTIVE`

**If `status=DRAINING` or `status=INACTIVE`:** Service is being deleted or is inactive.
```bash
# Solution: Recreate service or wait for previous operation to complete
aws ecs describe-services --cluster "$CLUSTER_NAME" --services "$SERVICE_NAME"
```

#### Step 3: Check Start Lambda Execution
```bash
# Get recent invocations
aws logs filter-log-events \
  --log-group-name "/aws/lambda/${SERVICE_NAME}-or-ecs-START" \
  --start-time $(date -d '10 minutes ago' +%s)000 \
  --region "$REGION" \
  --filter-pattern "Number of Messages"
```

**Expected:** Logs showing `Number of Messages: X` where X > 0

**If no logs in last 10 minutes:**
```bash
# Check EventBridge schedule status
aws scheduler get-schedule \
  --name "${SERVICE_NAME}-schedule-start" \
  --region "$REGION"
```

**If `State=DISABLED`:**
```bash
# Solution: Re-enable schedule
aws scheduler update-schedule \
  --name "${SERVICE_NAME}-schedule-start" \
  --state ENABLED \
  --region "$REGION"
```

#### Step 4: Manual Lambda Invocation
```bash
# Manually trigger Lambda to test
aws lambda invoke \
  --function-name "${SERVICE_NAME}-or-ecs-START" \
  --region "$REGION" \
  --log-type Tail \
  --query 'LogResult' \
  --output text \
  response.json | base64 -d

cat response.json
```

**Common Error Patterns:**

| Error Message | Cause | Solution |
|---------------|-------|----------|
| `AccessDeniedException` | Missing IAM permission | See [Fix IAM Permissions](#fix-iam-permissions) |
| `ResourceNotFoundException: Service not found` | Wrong service name | Verify `ecs_Name` in config |
| `ClusterNotFoundException` | Wrong cluster name | Verify `cluster_name` in config |
| `Task definition ... does not exist` | ECS service misconfigured | Check ECS service task definition |

#### Step 5: Check IAM Permissions
```bash
# Get Lambda execution role
LAMBDA_ROLE=$(aws lambda get-function \
  --function-name "${SERVICE_NAME}-or-ecs-START" \
  --region "$REGION" \
  --query 'Configuration.Role' \
  --output text)

# Check role policies
aws iam list-role-policies \
  --role-name $(basename "$LAMBDA_ROLE") \
  --query 'PolicyNames'

# Get inline policy document
aws iam get-role-policy \
  --role-name $(basename "$LAMBDA_ROLE") \
  --policy-name "ecs_update_sns_cloud_watch_production_policy"
```

**Expected:** Policy should include service ARN in `Resource` list.

### Resolution Procedures

#### Fix IAM Permissions
```bash
# Re-run IAM update script
cd /path/to/terraform-ecs-sqs-autoscaler
python update_iam_role.py \
  "$LAMBDA_ROLE" \
  "ecs_update_sns_cloud_watch_production_policy" \
  "$(terraform output -raw ecs_service_arn)" \
  "$(terraform output -raw sqs_queue_arn)" \
  "$(terraform output -raw lambda_function_arn)"
```

#### Manual Emergency Scale-Up
```bash
# Immediate workaround: Manually start service
aws ecs update-service \
  --cluster "$CLUSTER_NAME" \
  --service "$SERVICE_NAME" \
  --desired-count 1 \
  --region "$REGION"

# Verify task started
aws ecs describe-services \
  --cluster "$CLUSTER_NAME" \
  --services "$SERVICE_NAME" \
  --region "$REGION" \
  --query 'services[0].[desiredCount,runningCount,pendingCount]'
```

#### Re-deploy Lambda Function
```bash
cd /path/to/terraform-ecs-sqs-autoscaler

# Repackage Lambda
zip start_ecs.zip start_ecs.py

# Force redeployment
terraform apply -replace=aws_lambda_function.state_ecs
```

### Verification
```bash
# Wait 2 minutes, then check
sleep 120

# Verify service is running
aws ecs describe-services \
  --cluster "$CLUSTER_NAME" \
  --services "$SERVICE_NAME" \
  --query 'services[0].[desiredCount,runningCount]'

# Check messages are being processed
aws sqs get-queue-attributes \
  --queue-url "$SQS_URL" \
  --attribute-names ApproximateNumberOfMessages
```

**Success Criteria:**
- `desiredCount=1, runningCount=1`
- Queue depth decreasing over time

### Escalation
If issue persists after all steps:
1. Collect logs: `aws logs tail /aws/lambda/${SERVICE_NAME}-or-ecs-START --since 1h > logs.txt`
2. Screenshot of ECS service console
3. Terraform state: `terraform show > state.txt`
4. Escalate to infrastructure team with collected data

---

## Scenario 2: Service Won't Scale Down

**Symptoms:**
- SQS queue is empty (0 messages)
- ECS service continues running (desiredCount > 0)
- Unnecessary costs accumulating

### Diagnostic Steps

#### Step 1: Verify Queue Is Actually Empty
```bash
aws sqs get-queue-attributes \
  --queue-url "$SQS_URL" \
  --attribute-names All \
  --region "$REGION" \
  --query 'Attributes.{Visible:ApproximateNumberOfMessages,InFlight:ApproximateNumberOfMessagesNotVisible,Delayed:ApproximateNumberOfMessagesDelayed}'
```

**Expected:** All values = 0

**If InFlight > 0:** Messages are being processed. Wait for visibility timeout (default: 30s).

**If Delayed > 0:** Delayed messages scheduled for future delivery. Service should remain running.

#### Step 2: Check CloudWatch Alarm State
```bash
aws cloudwatch describe-alarms \
  --alarm-names "${SERVICE_NAME}-ecs-alarm-to-STOP" \
  --region "$REGION" \
  --query 'MetricAlarms[0].[AlarmName,StateValue,StateReason,ActionsEnabled]'
```

**Expected States:**

| State | Meaning | Action |
|-------|---------|--------|
| `ALARM` | Queue empty, should trigger shutdown | Check Lambda logs |
| `OK` | Queue has messages | Wait or check metric data |
| `INSUFFICIENT_DATA` | Metric not reporting | See [Alarm Issues](#scenario-4-cloudwatch-alarm-issues) |

**If `ActionsEnabled=false`:**
```bash
# Solution: Re-enable alarm actions
aws cloudwatch enable-alarm-actions \
  --alarm-names "${SERVICE_NAME}-ecs-alarm-to-STOP" \
  --region "$REGION"
```

#### Step 3: Check Alarm History
```bash
aws cloudwatch describe-alarm-history \
  --alarm-name "${SERVICE_NAME}-ecs-alarm-to-STOP" \
  --history-item-type StateUpdate \
  --max-records 5 \
  --region "$REGION"
```

**Look for:** Recent state change to `ALARM`

**If no recent ALARM state:** Alarm threshold may be misconfigured.

#### Step 4: Verify Alarm Metric Data
```bash
aws cloudwatch get-metric-statistics \
  --namespace AWS/SQS \
  --metric-name ApproximateNumberOfMessagesVisible \
  --dimensions Name=QueueName,Value=$(basename "$SQS_URL") \
  --start-time $(date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 60 \
  --statistics Average \
  --region "$REGION"
```

**Expected:** Recent datapoints with `Average=0`

**If no datapoints:** Metric not being published → SQS issue or wrong queue name.

#### Step 5: Check Stop Lambda Logs
```bash
aws logs filter-log-events \
  --log-group-name "/aws/lambda/${SERVICE_NAME}-or-ecs-STOP" \
  --start-time $(date -d '30 minutes ago' +%s)000 \
  --region "$REGION"
```

**Expected:** Recent logs showing shutdown attempt

**If no logs:** Lambda not being invoked by alarm.

#### Step 6: Verify Lambda Permission
```bash
aws lambda get-policy \
  --function-name "${SERVICE_NAME}-or-ecs-STOP" \
  --region "$REGION"
```

**Expected:** Policy statement allowing `lambda.alarms.cloudwatch.amazonaws.com` to invoke.

**Look for:**
```json
{
  "Sid": "AllowExecutionFromCloudWatch",
  "Effect": "Allow",
  "Principal": {"Service": "lambda.alarms.cloudwatch.amazonaws.com"},
  "Action": "lambda:InvokeFunction"
}
```

### Resolution Procedures

#### Fix Alarm Configuration
```bash
# Reconfigure alarm threshold (if needed)
cd /path/to/terraform-ecs-sqs-autoscaler
# Edit cloud_watch_to_stop.tf: threshold = 0

terraform plan
terraform apply
```

#### Manual Lambda Invocation
```bash
# Test stop Lambda manually
aws lambda invoke \
  --function-name "${SERVICE_NAME}-or-ecs-STOP" \
  --region "$REGION" \
  --log-type Tail \
  --query 'LogResult' \
  --output text \
  response.json | base64 -d

cat response.json
```

#### Force Alarm State
```bash
# Manually trigger alarm (for testing)
aws cloudwatch set-alarm-state \
  --alarm-name "${SERVICE_NAME}-ecs-alarm-to-STOP" \
  --state-value ALARM \
  --state-reason "Manual trigger for troubleshooting" \
  --region "$REGION"

# Wait 30 seconds
sleep 30

# Check if Lambda was invoked
aws logs tail /aws/lambda/${SERVICE_NAME}-or-ecs-STOP --since 1m --region "$REGION"
```

#### Manual Emergency Scale-Down
```bash
# Immediate workaround: Manually stop service
aws ecs update-service \
  --cluster "$CLUSTER_NAME" \
  --service "$SERVICE_NAME" \
  --desired-count 0 \
  --region "$REGION"
```

### Verification
```bash
# Verify service stopped
aws ecs describe-services \
  --cluster "$CLUSTER_NAME" \
  --services "$SERVICE_NAME" \
  --region "$REGION" \
  --query 'services[0].[desiredCount,runningCount]'
```

**Success Criteria:** `desiredCount=0, runningCount=0`

---

## Scenario 3: Lambda Function Errors

**Symptoms:**
- CloudWatch shows Lambda errors/throttles
- Autoscaling behaves erratically

### Diagnostic Steps

#### Step 1: Check Error Metrics
```bash
aws cloudwatch get-metric-statistics \
  --namespace AWS/Lambda \
  --metric-name Errors \
  --dimensions Name=FunctionName,Value="${SERVICE_NAME}-or-ecs-START" \
  --start-time $(date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 300 \
  --statistics Sum \
  --region "$REGION"
```

#### Step 2: Find Error Logs
```bash
aws logs filter-log-events \
  --log-group-name "/aws/lambda/${SERVICE_NAME}-or-ecs-START" \
  --filter-pattern "ERROR" \
  --start-time $(date -d '1 hour ago' +%s)000 \
  --region "$REGION"
```

#### Step 3: Check Throttles
```bash
aws cloudwatch get-metric-statistics \
  --namespace AWS/Lambda \
  --metric-name Throttles \
  --dimensions Name=FunctionName,Value="${SERVICE_NAME}-or-ecs-START" \
  --start-time $(date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 300 \
  --statistics Sum \
  --region "$REGION"
```

### Common Error Types and Solutions

#### Timeout Errors
```bash
# Check current timeout
aws lambda get-function-configuration \
  --function-name "${SERVICE_NAME}-or-ecs-START" \
  --query 'Timeout'

# Increase timeout (via Terraform)
cd /path/to/terraform-ecs-sqs-autoscaler
# Edit lambda_to_start.tf: timeout = 90
terraform apply
```

#### Out of Memory
```bash
# Check memory configuration
aws lambda get-function-configuration \
  --function-name "${SERVICE_NAME}-or-ecs-START" \
  --query '[MemorySize,MaxMemoryUsed]'

# Increase memory if needed (via Terraform)
# Edit lambda_to_start.tf: memory_size = 256
```

#### Throttling
```bash
# Increase reserved concurrency
aws lambda put-function-concurrency \
  --function-name "${SERVICE_NAME}-or-ecs-START" \
  --reserved-concurrent-executions 5 \
  --region "$REGION"
```

---

## Scenario 4: CloudWatch Alarm Issues

### INSUFFICIENT_DATA State

**Cause:** SQS metrics not being published

**Resolution:**
```bash
# Verify queue exists
aws sqs get-queue-url \
  --queue-name $(basename "$SQS_URL") \
  --region "$REGION"

# Check if queue has ever had messages (to trigger metrics)
aws cloudwatch get-metric-statistics \
  --namespace AWS/SQS \
  --metric-name ApproximateNumberOfMessagesVisible \
  --dimensions Name=QueueName,Value=$(basename "$SQS_URL") \
  --start-time $(date -u -d '24 hours ago' +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 3600 \
  --statistics Average \
  --region "$REGION"

# If no data ever: Send test message to initialize metrics
aws sqs send-message \
  --queue-url "$SQS_URL" \
  --message-body "Test message for metrics initialization" \
  --region "$REGION"
```

---

## Scenario 5: Terraform Deployment Failures

### State Lock Error

**Error:** `Error acquiring state lock`

**Solution:**
```bash
# List locks (requires DynamoDB table)
aws dynamodb scan \
  --table-name terraform-state-lock \
  --region "$REGION"

# Force unlock (use LOCK_ID from error message)
terraform force-unlock <LOCK_ID>
```

### Backend Initialization Failed

**Error:** `Failed to configure backend: NoSuchBucket`

**Solution:**
```bash
# Create S3 bucket
aws s3 mb s3://tfstate-bucket-123 --region "$REGION"

# Enable versioning
aws s3api put-bucket-versioning \
  --bucket tfstate-bucket-123 \
  --versioning-configuration Status=Enabled

# Reinitialize
terraform init
```

### Resource Already Exists

**Error:** `AlreadyExists: Function already exists`

**Solution:**
```bash
# Import existing resource
terraform import aws_lambda_function.state_ecs "${SERVICE_NAME}-or-ecs-START"

# Then apply
terraform apply
```

---

## Emergency Procedures

### Complete System Shutdown

```bash
# 1. Disable all automation
aws scheduler update-schedule \
  --name "${SERVICE_NAME}-schedule-start" \
  --state DISABLED \
  --region "$REGION"

aws cloudwatch disable-alarm-actions \
  --alarm-names "${SERVICE_NAME}-ecs-alarm-to-STOP" \
  --region "$REGION"

# 2. Stop ECS service
aws ecs update-service \
  --cluster "$CLUSTER_NAME" \
  --service "$SERVICE_NAME" \
  --desired-count 0 \
  --region "$REGION"

# 3. Verify shutdown
aws ecs describe-services \
  --cluster "$CLUSTER_NAME" \
  --services "$SERVICE_NAME" \
  --region "$REGION"
```

### Complete System Reset

```bash
# 1. Destroy infrastructure
cd /path/to/terraform-ecs-sqs-autoscaler
terraform workspace select "$SERVICE_NAME"
terraform destroy -auto-approve

# 2. Clean state
terraform workspace select default
terraform workspace delete "$SERVICE_NAME"

# 3. Redeploy from scratch
terraform workspace new "$SERVICE_NAME"
zip start_ecs.zip start_ecs.py
zip stop_ecs.zip stop_ecs.py
terraform apply -auto-approve

# 4. Update IAM
python update_iam_role.py <args>
```

---

## Post-Incident Checklist

After resolving an incident:

- [ ] Document root cause in incident tracking system
- [ ] Update runbook with new learnings
- [ ] Review relevant Architecture Decision Record
- [ ] Check if monitoring/alerting can detect issue earlier
- [ ] Consider preventive measures (e.g., more validation, better defaults)
- [ ] Schedule blameless postmortem if P1/P2 incident

---

## Contact Information

**Escalation Path:**
1. Check #devops-alerts Slack channel
2. Page on-call DevOps engineer: [PagerDuty link]
3. Escalate to Platform Team Lead: [Contact info]

**Resource Links:**
- CloudWatch Dashboard: [Link to dashboard]
- Terraform State S3: s3://tfstate-bucket-123/zero-ecs-prod/
- Jenkins Pipeline: [Link to Jenkins job]
- Internal Wiki: [Link to documentation]

---

## Appendix: Useful Queries

### CloudWatch Insights Query: Recent Scaling Events
```sql
fields @timestamp, @message
| filter @message like /updated with 1 Task/ or @message like /been ShutDown/
| sort @timestamp desc
| limit 20
```

### CloudWatch Insights Query: Lambda Errors
```sql
fields @timestamp, @message
| filter @type = "ERROR" or @message like /Exception/
| sort @timestamp desc
| limit 50
```

### AWS CLI: Bulk Service Check
```bash
for service in service-a service-b service-c; do
  echo "=== $service ==="
  aws ecs describe-services \
    --cluster service-x-cluster \
    --services "$service" \
    --query 'services[0].[desiredCount,runningCount]' \
    --output text
done
```

---

## 🧑‍💻 Author

*Md. Sarowar Alam*  
Lead DevOps Engineer, Hogarth Worldwide  
📧 Email: sarowar@hotmail.com  
🔗 LinkedIn: https://www.linkedin.com/in/sarowar/

---
