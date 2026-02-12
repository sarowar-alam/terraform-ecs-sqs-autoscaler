# Quick Start Guide

## 5-Minute Setup

### Prerequisites Check
```bash
# Verify Terraform installed
terraform version  # Should be >= 1.5.0

# Verify AWS credentials
aws sts get-caller-identity

# Verify Python installed
python --version  # Should be >= 3.12
```

### Deploy in 5 Steps

**1. Package Lambda functions:**
```bash
zip start_ecs.zip start_ecs.py
zip stop_ecs.zip stop_ecs.py
```

**2. Configure variables:**
```bash
# Edit config.auto.tfvars with your values
vi config.auto.tfvars
```

**3. Deploy infrastructure:**
```bash
terraform init
terraform workspace new my-service
terraform apply -auto-approve
```

**4. Update IAM permissions:**
```bash
python update_iam_role.py \
  "$(terraform output -raw iam_role_arn)" \
  "ecs_update_sns_cloud_watch_production_policy" \
  "$(terraform output -raw ecs_service_arn)" \
  "$(terraform output -raw sqs_queue_arn)" \
  "$(terraform output -raw lambda_function_arn)"
```

**5. Verify:**
```bash
# Check resources created
terraform output

# Watch logs
aws logs tail /aws/lambda/my-service-or-ecs-START --follow
```

---

## Common Commands

### Check Current State
```bash
# ECS service status
aws ecs describe-services \
  --cluster service-x-cluster \
  --services my-service \
  --query 'services[0].[desiredCount,runningCount]' \
  --output table

# SQS queue depth
aws sqs get-queue-attributes \
  --queue-url <YOUR_SQS_URL> \
  --attribute-names ApproximateNumberOfMessages \
  --query 'Attributes.ApproximateNumberOfMessages'

# CloudWatch alarm status
aws cloudwatch describe-alarms \
  --alarm-names my-service-ecs-alarm-to-STOP \
  --query 'MetricAlarms[0].StateValue' \
  --output text
```

### View Logs
```bash
# Start Lambda logs (last 10 minutes)
aws logs tail /aws/lambda/my-service-or-ecs-START --since 10m

# Stop Lambda logs (follow mode)
aws logs tail /aws/lambda/my-service-or-ecs-STOP --follow

# Filter for errors
aws logs filter-log-events \
  --log-group-name /aws/lambda/my-service-or-ecs-START \
  --filter-pattern "ERROR"
```

### Manual Control
```bash
# Force start (bypass automation)
aws ecs update-service \
  --cluster service-x-cluster \
  --service my-service \
  --desired-count 1

# Force stop
aws ecs update-service \
  --cluster service-x-cluster \
  --service my-service \
  --desired-count 0

# Disable auto-start temporarily
aws scheduler update-schedule \
  --name my-service-schedule-start \
  --state DISABLED

# Re-enable auto-start
aws scheduler update-schedule \
  --name my-service-schedule-start \
  --state ENABLED

# Disable auto-stop temporarily
aws cloudwatch disable-alarm-actions \
  --alarm-names my-service-ecs-alarm-to-STOP

# Re-enable auto-stop
aws cloudwatch enable-alarm-actions \
  --alarm-names my-service-ecs-alarm-to-STOP
```

### Troubleshooting
```bash
# Test Lambda function manually
aws lambda invoke \
  --function-name my-service-or-ecs-START \
  --payload '{}' \
  response.json

# Check IAM permissions
aws lambda get-policy \
  --function-name my-service-or-ecs-START

# View CloudWatch alarm history
aws cloudwatch describe-alarm-history \
  --alarm-name my-service-ecs-alarm-to-STOP \
  --max-records 5
```

### Update Deployment
```bash
# Update configuration
terraform plan
terraform apply

# Update Lambda code only
zip start_ecs.zip start_ecs.py
terraform apply -replace=aws_lambda_function.state_ecs

# Refresh IAM permissions after changes
python update_iam_role.py <iam_role> <policy_name> <service_arn> <sqs_arn> <lambda_arn>
```

### Cleanup
```bash
# Destroy specific service
terraform workspace select my-service
terraform destroy

# Delete workspace
terraform workspace select default
terraform workspace delete my-service
```

---

## Configuration Templates

### Minimal config.auto.tfvars
```terraform
region       = "us-west-2"
cluster_name = "service-x-cluster"
ecs_Name     = "my-service"
sqs_url      = "https://sqs.us-west-2.amazonaws.com/123456789012/my-queue"
iam_role_arn = "arn:aws:iam::123456789012:role/lambda-execution-role"

tag_environment = "Production"
tag_system      = "Service-X"
tag_owner       = "User-1"
cost_app        = "ServiceX-Prod"
tag_company     = "Company-B"
```

### Jenkins Pipeline Parameters
```
ecs_cluster_name: service-x-cluster
ecs_service_name: my-service
sqs_url: https://sqs.us-west-2.amazonaws.com/123456789012/my-queue
iam_role_arn: arn:aws:iam::123456789012:role/lambda-execution-role
iam_role_policyname: ecs_update_sns_cloud_watch_production_policy
my_environment: Production
my_system: Service-X
my_owner: User-1
my_cost_app: ServiceX-Prod
my_company: Company-B
```

---

## Quick Health Check

Run this to verify everything is working:

```bash
#!/bin/bash
echo "=== ECS Autoscaler Health Check ==="
echo ""

echo "1. Lambda Functions:"
aws lambda list-functions \
  --query 'Functions[?contains(FunctionName,`my-service`)].[FunctionName,State,LastUpdateStatus]' \
  --output table

echo ""
echo "2. CloudWatch Alarm:"
aws cloudwatch describe-alarms \
  --alarm-names my-service-ecs-alarm-to-STOP \
  --query 'MetricAlarms[0].[AlarmName,StateValue,ActionsEnabled]' \
  --output table

echo ""
echo "3. EventBridge Schedule:"
aws scheduler get-schedule \
  --name my-service-schedule-start \
  --query '[Name,State,ScheduleExpression]' \
  --output table

echo ""
echo "4. ECS Service:"
aws ecs describe-services \
  --cluster service-x-cluster \
  --services my-service \
  --query 'services[0].[serviceName,status,desiredCount,runningCount]' \
  --output table

echo ""
echo "5. SQS Queue:"
aws sqs get-queue-attributes \
  --queue-url <YOUR_SQS_URL> \
  --attribute-names ApproximateNumberOfMessages \
  --query 'Attributes.ApproximateNumberOfMessages' \
  --output text

echo ""
echo "=== Health Check Complete ==="
```

---

## Emergency Procedures

### Service Won't Start

1. **Check SQS queue has messages:**
   ```bash
   aws sqs get-queue-attributes --queue-url <URL> --attribute-names ApproximateNumberOfMessages
   ```

2. **Manually trigger start Lambda:**
   ```bash
   aws lambda invoke --function-name my-service-or-ecs-START --payload '{}' out.json
   cat out.json
   ```

3. **Check Lambda logs for errors:**
   ```bash
   aws logs tail /aws/lambda/my-service-or-ecs-START --since 5m
   ```

4. **Force manual start as fallback:**
   ```bash
   aws ecs update-service --cluster service-x-cluster --service my-service --desired-count 1
   ```

### Service Won't Stop

1. **Check queue is actually empty:**
   ```bash
   aws sqs get-queue-attributes --queue-url <URL> --attribute-names All
   ```

2. **Check alarm state:**
   ```bash
   aws cloudwatch describe-alarms --alarm-names my-service-ecs-alarm-to-STOP
   ```

3. **Manually trigger alarm:**
   ```bash
   aws cloudwatch set-alarm-state \
     --alarm-name my-service-ecs-alarm-to-STOP \
     --state-value ALARM \
     --state-reason "Manual trigger for testing"
   ```

4. **Force manual stop as fallback:**
   ```bash
   aws ecs update-service --cluster service-x-cluster --service my-service --desired-count 0
   ```

### Complete System Reset

```bash
# 1. Stop all automation
aws scheduler update-schedule --name my-service-schedule-start --state DISABLED
aws cloudwatch disable-alarm-actions --alarm-names my-service-ecs-alarm-to-STOP

# 2. Set ECS service to desired state
aws ecs update-service --cluster service-x-cluster --service my-service --desired-count 1

# 3. Verify system is stable
sleep 60
aws ecs describe-services --cluster service-x-cluster --services my-service

# 4. Re-enable automation
aws scheduler update-schedule --name my-service-schedule-start --state ENABLED
aws cloudwatch enable-alarm-actions --alarm-names my-service-ecs-alarm-to-STOP

# 5. Monitor for 5 minutes
aws logs tail /aws/lambda/my-service-or-ecs-START --follow
```

---

## Performance Tuning

### Reduce Startup Latency
Edit `schedule_to_start_lambda.tf`:
```terraform
schedule_expression = "rate(30 seconds)"  # More frequent checks
```

### Reduce Lambda Costs
Edit `schedule_to_start_lambda.tf`:
```terraform
schedule_expression = "rate(5 minutes)"  # Less frequent checks
```

### Adjust Shutdown Delay
Edit `cloud_watch_to_stop.tf`:
```terraform
evaluation_periods = 2  # Wait 2 periods (60 seconds total)
```

### Increase Startup Confidence
Edit `start_ecs.py`:
```python
for i in range(6):  # Check 6 times instead of 4
    # ... existing code ...
    if i < 5:
        time.sleep(10)  # Check every 10 seconds
```

---

## Monitoring Dashboard

Create a CloudWatch dashboard:

```bash
# Save this to dashboard.json
cat > dashboard.json << 'EOF'
{
  "widgets": [
    {
      "type": "metric",
      "properties": {
        "metrics": [
          ["AWS/SQS", "ApproximateNumberOfMessagesVisible", {"stat": "Average"}]
        ],
        "period": 60,
        "stat": "Average",
        "region": "us-west-2",
        "title": "SQS Queue Depth"
      }
    },
    {
      "type": "metric",
      "properties": {
        "metrics": [
          ["AWS/ECS", "CPUUtilization", {"stat": "Average"}],
          [".", "MemoryUtilization", {"stat": "Average"}]
        ],
        "period": 300,
        "stat": "Average",
        "region": "us-west-2",
        "title": "ECS Service Utilization"
      }
    },
    {
      "type": "metric",
      "properties": {
        "metrics": [
          ["AWS/Lambda", "Invocations", {"stat": "Sum"}],
          [".", "Errors", {"stat": "Sum"}]
        ],
        "period": 300,
        "stat": "Sum",
        "region": "us-west-2",
        "title": "Lambda Execution Metrics"
      }
    }
  ]
}
EOF

# Create dashboard
aws cloudwatch put-dashboard \
  --dashboard-name ECS-Autoscaler-my-service \
  --dashboard-body file://dashboard.json
```

---

## Additional Resources

- **Full Documentation**: See [README.md](README.md)
- **AWS ECS Documentation**: https://docs.aws.amazon.com/ecs/
- **Terraform AWS Provider**: https://registry.terraform.io/providers/hashicorp/aws/latest/docs
- **AWS Lambda Python**: https://docs.aws.amazon.com/lambda/latest/dg/lambda-python.html

---

## 🧑‍💻 Author

*Md. Sarowar Alam*  
Lead DevOps Engineer, Hogarth Worldwide  
📧 Email: sarowar@hotmail.com  
🔗 LinkedIn: https://www.linkedin.com/in/sarowar/

---
