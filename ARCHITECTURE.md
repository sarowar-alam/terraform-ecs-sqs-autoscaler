# Architecture Decision Records

## Overview

This document captures key architectural decisions, their rationale, and trade-offs made in the ECS SQS-based autoscaler implementation.

---

## ADR-001: Dual Trigger Mechanism (EventBridge + CloudWatch)

**Status:** Accepted

**Context:**
We need reliable automatic scaling from 0→1 and 1→0 based on SQS queue state.

**Decision:**
Implement two independent trigger mechanisms:
1. **EventBridge Scheduler** (rate: 1 minute) → triggers start Lambda
2. **CloudWatch Alarm** (queue empty) → triggers stop Lambda

**Rationale:**

| Approach | Pros | Cons |
|----------|------|------|
| EventBridge only | Simple, predictable | Slow shutdown (waits for next poll) |
| CloudWatch only | Fast reaction | No recovery if tasks crash |
| **Both (chosen)** | ✅ Fast shutdown, ✅ Resilient | Slightly higher cost (~$1/month) |

**Consequences:**
- Start Lambda runs constantly (43,200/month) but only scales when needed
- Stop Lambda runs rarely (~20/month) triggered by alarm
- System self-heals if tasks are manually stopped
- Total cost: ~$2/month per service

**Alternatives Considered:**
- **SQS Lambda Trigger**: Requires messages to invoke Lambda, can't scale to zero easily
- **Step Functions**: More complex, higher cost, unnecessary orchestration
- **ECS Service Auto Scaling**: Can't scale to zero, requires ≥1 task

---

## ADR-002: Scale to 1, Not N

**Status:** Accepted

**Context:**
When starting the service, should we scale to 1 task or calculate optimal task count based on queue depth?

**Decision:**
Always scale to exactly 1 task when queue has messages.

**Rationale:**
- ECS Service Auto Scaling (target tracking) handles horizontal scaling beyond 1 task
- This module focuses exclusively on the 0↔1 transition (the "zero-task" problem)
- Simpler logic reduces failure modes
- Faster deployment (starting 1 task is faster than N tasks)

**Implementation:**
```python
if num_messages > 0 and active_task_count == 0:
    ecs_client.update_service(desiredCount=1)
```

**Integration Pattern:**
```
This Module:      0 ←→ 1
                       ↓
ECS Auto Scaling: 1 ←→ N (based on CPU/memory/custom metrics)
```

**Consequences:**
- Must configure ECS Service Auto Scaling separately for workloads needing >1 task
- Startup latency: ~30 seconds (1 task start) + auto-scaling response time
- Reduced complexity in Lambda functions

---

## ADR-003: Polling Frequency (1 Minute)

**Status:** Accepted

**Context:**
EventBridge scheduler can trigger Lambda as frequently as every 1 minute. What's the optimal frequency?

**Decision:**
Poll every 1 minute.

**Analysis:**

| Frequency | Lambda Invocations/Month | Cost | Avg Startup Latency | Use Case |
|-----------|-------------------------|------|---------------------|----------|
| 30 seconds | 86,400 | $2.00 | 15 seconds | Real-time critical |
| **1 minute (chosen)** | **43,200** | **$1.00** | **30 seconds** | **Standard batch** |
| 5 minutes | 8,640 | $0.20 | 2.5 minutes | Cost-sensitive |
| 15 minutes | 2,880 | $0.06 | 7.5 minutes | Non-urgent batch |

**Rationale:**
- Most SQS-driven workloads tolerate 30-60 second startup delay
- 1-minute polling strikes balance between cost and responsiveness
- CloudWatch Alarm handles shutdown with sub-minute latency (no polling needed)

**Configuration Override:**
To change frequency, edit `schedule_to_start_lambda.tf`:
```terraform
schedule_expression = "rate(5 minutes)"  # Adjust as needed
```

**Monitoring:**
Track "time from message arrival to task start" metric to validate this decision.

---

## ADR-004: Multi-Check Logic in Start Lambda

**Status:** Accepted

**Context:**
Single queue check might give false reading due to SQS visibility timeout or race conditions.

**Decision:**
Start Lambda checks queue 4 times over 45 seconds before deciding.

**Implementation:**
```python
for i in range(4):  # Check 4 times
    num_messages = get_queue_attributes()
    if num_messages > 0 and active_task_count == 0:
        update_service(desiredCount=1)
    if i < 3:
        time.sleep(15)  # Wait 15 seconds between checks
```

**Rationale:**
- **Problem**: Message visibility timeout can cause temporary "empty" readings
- **Solution**: Multiple checks increase confidence
- **Trade-off**: Adds 45 seconds to Lambda execution time (but cost negligible)

**Why 4 Checks?**
- SQS default visibility timeout: 30 seconds
- 4 checks × 15 seconds = 45 seconds coverage window
- Catches messages that become visible during execution

**Consequences:**
- Lambda timeout increased to 60 seconds (from default 3)
- Higher confidence in scaling decisions
- Prevents thrashing (rapid start/stop cycles)

---

## ADR-005: Stop Lambda Metrics Collection

**Status:** Accepted

**Context:**
Before scaling to zero, should we collect ECS task metrics?

**Decision:**
Yes, collect CPU, memory, and network utilization before shutdown.

**Implementation:**
```python
cpu_utilization = cloudwatch.get_metric_statistics(...)
memory_utilization = cloudwatch.get_metric_statistics(...)
network_bandwidth = cloudwatch.get_metric_statistics(...)

logger.info(f"Shutdown complete. CPU: {cpu_utilization}%, Memory: {memory}%")
```

**Rationale:**
- Historical metrics lost once tasks stop
- Data useful for:
  - Right-sizing Fargate task definitions
  - Cost optimization analysis
  - Detecting resource-constrained workloads
  - Capacity planning

**Consequences:**
- Additional CloudWatch API calls (~15/month)
- Stop Lambda timeout: 30 seconds (sufficient for API calls)
- Logs contain valuable operational data

**Example Log Output:**
```
ECS my-service been shutdown. CPU: 23.4%, Memory: 41.2%, Network: 1024576, TimeStamp: 2026-02-12 14:32:10
```

---

## ADR-006: Terraform Workspaces for Multi-Service

**Status:** Accepted

**Context:**
Need to manage autoscaling for multiple ECS services in same account/region.

**Decision:**
Use Terraform workspaces, one per ECS service.

**Pattern:**
```bash
terraform workspace new service-a
terraform apply  # Creates resources for service-a

terraform workspace new service-b
terraform apply  # Creates resources for service-b
```

**Rationale:**

| Approach | Pros | Cons |
|----------|------|------|
| Separate folders | Clear isolation | Code duplication, drift risk |
| Modules | Reusable | Complex state management |
| **Workspaces (chosen)** | ✅ Single codebase, ✅ Per-service state | Workspace switching required |

**State Structure:**
```
S3: tfstate-bucket-123/
  └── zero-ecs-prod/
      ├── service-a/
      │   └── ecs-zero.tfstate
      ├── service-b/
      │   └── ecs-zero.tfstate
      └── default/
          └── ecs-zero.tfstate
```

**Consequences:**
- Must remember to select correct workspace before operations
- Each service has independent lifecycle
- Shared backend configuration prevents state conflicts

**Best Practice:**
```bash
# Always verify workspace before apply
terraform workspace show
terraform apply
```

---

## ADR-007: IAM Permission Management

**Status:** Accepted

**Context:**
Lambda functions need permissions to:
- ECS: Describe and update services
- SQS: Get queue attributes
- CloudWatch: Get metrics

**Decision:**
- Use existing IAM role (provided as input variable)
- Post-deployment script (`update_iam_role.py`) appends resource ARNs to inline policy

**Why Not Create IAM Role in Terraform?**

| Approach | Pros | Cons |
|----------|------|------|
| Create new role | Full Terraform management | ❌ Requires IAM create permissions |
| **Use existing + update (chosen)** | ✅ Works with restricted permissions | Manual step required |

**Implementation:**
1. Terraform creates Lambda functions with provided `iam_role_arn`
2. User runs `update_iam_role.py` to append resource ARNs
3. Script finds `Sid: "UpdateHereOnly"` statement and adds ARNs

**Rationale:**
- Many organizations restrict IAM role creation
- Existing role likely already has necessary permissions
- Append-only approach is safe (doesn't remove permissions)

**Consequences:**
- Two-step deployment (Terraform + Python script)
- Requires AWS CLI credentials with `iam:PutRolePolicy` permission
- Can't fully automate in single `terraform apply`

**Future Enhancement:**
Could use Terraform `null_resource` with `local-exec` provisioner to automate, but adds complexity.

---

## ADR-008: CloudWatch Alarm Configuration

**Status:** Accepted

**Context:**
When should the alarm trigger to stop ECS tasks?

**Decision:**
- **Metric**: `ApproximateNumberOfMessagesVisible`
- **Threshold**: `<= 0`
- **Evaluation Period**: 30 seconds (1 period)
- **Missing Data Treatment**: `notBreaching`

**Implementation:**
```terraform
resource "aws_cloudwatch_metric_alarm" "ecs_cpu_alarm" {
  comparison_operator = "LessThanOrEqualToThreshold"
  evaluation_periods  = 1
  period              = 30
  threshold           = 0
  treat_missing_data  = "notBreaching"
}
```

**Design Choices:**

**Why 30 seconds period?**
- SQS metrics update every ~1 minute
- 30 seconds balances responsiveness vs false alarms
- Faster than typical message processing time

**Why `treat_missing_data = "notBreaching"`?**
- SQS metrics occasionally have gaps
- Prevents false shutdowns during metric collection delays
- Conservative approach (keeps tasks running when uncertain)

**Why threshold = 0, not 1?**
- Strict empty queue requirement
- Prevents shutdown while work remains
- CloudWatch alarm uses `<=`, so 0 messages triggers shutdown

**Alternatives Considered:**
- **Threshold = 1**: Would shutdown with 1 message remaining (risky)
- **Evaluation periods = 2**: Slower shutdown, but more confident (good for production)
- **ApproximateNumberOfMessagesNotVisible**: Tracks in-flight messages, but complicates logic

**Tuning Guide:**
```terraform
# Conservative (slower shutdown, fewer false alarms)
evaluation_periods = 2  # Wait 60 seconds
threshold = 0

# Aggressive (faster shutdown, potential false alarms)
evaluation_periods = 1  # Wait 30 seconds
threshold = 1
```

---

## ADR-009: Python Runtime Version

**Status:** Accepted

**Context:**
Which Python runtime version for Lambda functions?

**Decision:**
Python 3.12

**Rationale:**
- Latest stable runtime with extended support (Apr 2029)
- Better performance vs 3.11 (10-20% faster startup)
- No dependencies beyond boto3 (included in runtime)
- Backward compatible with existing code

**Version History:**

| Version | GA Date | End of Support | Notes |
|---------|---------|----------------|-------|
| 3.8 | Oct 2019 | Oct 2024 | ❌ Deprecated |
| 3.9 | Oct 2020 | Apr 2025 | ⚠️ Soon deprecated |
| 3.11 | Apr 2023 | Apr 2027 | ✅ Supported |
| **3.12 (chosen)** | **Nov 2023** | **Apr 2029** | ✅ **Latest** |

**Migration Path:**
```terraform
# In lambda_to_start.tf and lambda_to_stop.tf
runtime = "python3.13"  # When available
```

**Consequences:**
- No code changes needed when upgrading runtime
- Must monitor AWS deprecation notices
- Lambda functions remain supported until 2029

---

## ADR-010: Logging and Observability

**Status:** Accepted

**Context:**
How to ensure visibility into autoscaling operations?

**Decision:**
Implement comprehensive logging in both Lambda functions with structured output.

**Implementation:**

**Start Lambda:**
```python
print(f"SQS {queue_name} Number of Messages: {num_messages} TimeStamp: {timestamp}")
print(f"ECS {service_name} updated with 1 Task. TimeStamp: {timestamp}")
```

**Stop Lambda:**
```python
logger.info(f"Approximate Number of Messages: {num_messages} TimeStamp: {timestamp}")
logger.info(f"ECS Service {service_name}, CPU: {cpu}%, Memory: {mem}%, TimeStamp: {timestamp}")
logger.info(f"ECS {service_name} been ShutDown. CPU: {cpu}%, Memory: {mem}%, Network: {network}")
```

**Rationale:**
- Timestamp every action for correlation with ECS events
- Include service/cluster names for multi-tenant debugging
- Log metrics before shutdown (data preservation)
- Use structured format for log parsing

**CloudWatch Integration:**
- All logs sent to `/aws/lambda/<function-name>`
- Default retention: 30 days (configurable)
- Searchable via CloudWatch Insights

**Sample Query:**
```sql
fields @timestamp, @message
| filter @message like /been ShutDown/
| stats count() by bin(5m)
```

**Consequences:**
- Minimal additional cost (~$0.50/month for logs)
- Enables debugging and audit compliance
- Metrics collection adds ~2 seconds to stop Lambda execution

---

## ADR-011: State Backend (S3)

**Status:** Accepted

**Context:**
Where to store Terraform state for shared access and safety?

**Decision:**
S3 backend with workspace-based key prefix.

**Implementation:**
```terraform
terraform {
  backend "s3" {
    bucket = "tfstate-bucket-123"
    workspace_key_prefix = "zero-ecs-prod"
    key = "prod/ecs-zero.tfstate"
    region = "us-west-2"
  }
}
```

**Comparison:**

| Backend | Pros | Cons |
|---------|------|------|
| Local | Simple | ❌ No collaboration, ❌ No locking |
| Terraform Cloud | Free tier, collaboration | Requires account, external dependency |
| **S3 (chosen)** | ✅ Team access, ✅ Versioning, ✅ Locking | Requires S3 bucket setup |

**Requirements:**
1. **S3 Bucket**: Must exist before `terraform init`
2. **Versioning**: Recommended for state recovery
3. **Encryption**: Server-side encryption enabled
4. **DynamoDB Table** (optional): For state locking

**Setup:**
```bash
# Create bucket
aws s3 mb s3://tfstate-bucket-123 --region us-west-2

# Enable versioning
aws s3api put-bucket-versioning \
  --bucket tfstate-bucket-123 \
  --versioning-configuration Status=Enabled

# Enable encryption
aws s3api put-bucket-encryption \
  --bucket tfstate-bucket-123 \
  --server-side-encryption-configuration '{
    "Rules": [{"ApplyServerSideEncryptionByDefault": {"SSEAlgorithm": "AES256"}}]
  }'
```

**State Structure:**
```
s3://tfstate-bucket-123/
└── zero-ecs-prod/
    ├── service-a/prod/ecs-zero.tfstate        # Workspace "service-a"
    ├── service-b/prod/ecs-zero.tfstate        # Workspace "service-b"
    └── default/prod/ecs-zero.tfstate          # Default workspace
```

**Consequences:**
- Team can collaborate on infrastructure
- State history preserved (can rollback)
- Risk: S3 bucket deletion would lose state (mitigate with versioning + backup)

---

## ADR-012: Lambda Packaging Strategy

**Status:** Accepted

**Context:**
How to package and deploy Lambda function code?

**Decision:**
Simple ZIP archive with single Python file, no layers or containers.

**Implementation:**
```bash
zip start_ecs.zip start_ecs.py
zip stop_ecs.zip stop_ecs.py
```

**Rationale:**
- No external dependencies beyond boto3 (included in runtime)
- Simple deployment process
- Fast cold start (<500ms)
- Easy to audit (single file)

**Comparison:**

| Method | Use Case | Pros | Cons |
|--------|----------|------|------|
| **ZIP (chosen)** | **No dependencies** | ✅ **Simple**, ✅ **Fast** | Limited to 50MB |
| Lambda Layer | Shared dependencies | Reuse across functions | Overhead for simple cases |
| Container Image | Complex dependencies | Flexible | Slower cold start, ECR management |

**When to Migrate:**
If future requirements add dependencies (e.g., pandas, requests):
```bash
pip install -t package/ pandas
cd package && zip -r ../start_ecs.zip .
cd .. && zip -g start_ecs.zip start_ecs.py
```

**Consequences:**
- Manual packaging step before deployment
- Could automate with Makefile or CI/CD
- Trade-off: Simplicity vs automation

---

## ADR-013: Region Configuration

**Status:** Accepted

**Context:**
All resources must deploy to same AWS region.

**Decision:**
Single-region deployment with region as input variable.

**Implementation:**
```terraform
provider "aws" {
  region = var.region  # From config.auto.tfvars
}
```

**Rationale:**
- ECS cluster, SQS queue, and Lambda must be in same region
- No cross-region use case for this workload
- Simplifies IAM permissions and networking

**Multi-Region Support:**
Not implemented. Would require:
- Provider aliases for each region
- Duplicated resources per region
- Cross-region SQS/SNS triggers (complex)

**Disaster Recovery:**
For DR, deploy separate stacks per region:
```bash
# Primary region
terraform workspace new service-a-us-west-2
terraform apply -var="region=us-west-2"

# DR region
terraform workspace new service-a-us-east-1
terraform apply -var="region=us-east-1"
```

**Consequences:**
- Simple, clear architecture
- No hidden cross-region costs
- DR requires separate deployment

---

## Decision Review Schedule

These ADRs should be reviewed:
- **Quarterly**: Check for AWS service updates (new features, deprecations)
- **Annually**: Validate cost/performance assumptions
- **On Incident**: After any autoscaling failure, review relevant ADR

**Next Review:** 2026-Q2

---

## References

- [Michael Nygard's ADR Template](https://github.com/joelparkerhenderson/architecture-decision-record)
- [AWS Lambda Best Practices](https://docs.aws.amazon.com/lambda/latest/dg/best-practices.html)
- [Terraform Workspaces](https://www.terraform.io/docs/language/state/workspaces.html)
- [SQS Metrics](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/sqs-monitoring-using-cloudwatch.html)

---

## 🧑‍💻 Author

*Md. Sarowar Alam*  
Lead DevOps Engineer, Hogarth Worldwide  
📧 Email: sarowar@hotmail.com  
🔗 LinkedIn: https://www.linkedin.com/in/sarowar/

---
