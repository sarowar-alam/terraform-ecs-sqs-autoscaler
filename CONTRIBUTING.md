# Contributing Guide

## Welcome

Thank you for contributing to the ECS SQS-based autoscaler! This guide will help you understand the development workflow, coding standards, and testing procedures.

---

## Quick Links

- **Main Documentation**: [README.md](README.md)
- **Architecture**: [ARCHITECTURE.md](ARCHITECTURE.md)
- **Operations**: [RUNBOOK.md](RUNBOOK.md)
- **Quick Start**: [QUICKSTART.md](QUICKSTART.md)

---

## Getting Started

### Development Environment Setup

**Prerequisites:**
```bash
# Terraform
brew install terraform  # macOS
# or: choco install terraform  # Windows
# or: apt install terraform  # Linux

# AWS CLI
brew install awscli  # macOS
# or: pip install awscli

# Python
python --version  # Should be >= 3.12

# Code editors (recommended)
# - VS Code with HashiCorp Terraform extension
# - VS Code with Python extension
```

**Clone and Setup:**
```bash
git clone git@github.com:company-b/devops-terraform.git
cd terraform-ecs-sqs-autoscaler

# Create test environment
terraform workspace new dev-test

# Configure test variables
cp config.auto.tfvars config.dev.tfvars
# Edit config.dev.tfvars with test values
```

---

## Development Workflow

### 1. Create Feature Branch

```bash
git checkout -b feature/your-feature-name
# or
git checkout -b bugfix/issue-123
```

**Branch Naming Convention:**
- `feature/` - New features
- `bugfix/` - Bug fixes
- `hotfix/` - Urgent production fixes
- `docs/` - Documentation updates
- `refactor/` - Code refactoring

### 2. Make Changes

Follow the coding standards below for:
- Terraform files: [Terraform Standards](#terraform-coding-standards)
- Python files: [Python Standards](#python-coding-standards)

### 3. Test Locally

```bash
# Validate Terraform syntax
terraform fmt -check
terraform validate

# Plan changes
terraform workspace select dev-test
terraform plan -var-file=config.dev.tfvars

# Apply to test environment
terraform apply -var-file=config.dev.tfvars
```

### 4. Test Lambda Functions

```bash
# Package Lambda functions
zip start_ecs.zip start_ecs.py
zip stop_ecs.zip stop_ecs.py

# Deploy to test environment
terraform apply -var-file=config.dev.tfvars

# Manual test
aws lambda invoke \
  --function-name dev-test-or-ecs-START \
  --payload '{}' \
  response.json

# Check logs
aws logs tail /aws/lambda/dev-test-or-ecs-START --follow
```

### 5. Commit Changes

```bash
# Stage changes
git add .

# Commit with descriptive message
git commit -m "feat: Add configurable alarm evaluation periods

- Add new variable alarm_evaluation_periods
- Update cloud_watch_to_stop.tf to use variable
- Update documentation with new parameter
- Tested with dev-test environment"
```

**Commit Message Format:**
```
<type>: <subject>

<body>

<footer>
```

**Types:**
- `feat`: New feature
- `fix`: Bug fix
- `docs`: Documentation changes
- `style`: Code style changes (formatting, no logic change)
- `refactor`: Code refactoring
- `test`: Adding or updating tests
- `chore`: Maintenance tasks

### 6. Push and Create Pull Request

```bash
git push origin feature/your-feature-name
```

Create PR with:
- Clear description of changes
- References to related issues
- Screenshots/logs from testing
- Checklist of testing performed

### 7. Code Review

Address reviewer feedback:
```bash
# Make changes based on feedback
git add .
git commit -m "fix: Address PR feedback - improve error handling"
git push origin feature/your-feature-name
```

### 8. Merge

Once approved:
- Squash and merge (preferred for clean history)
- Or rebase and merge (for preserving commit history)

---

## Coding Standards

### Terraform Coding Standards

#### File Organization

```terraform
# 1. Resource blocks
resource "aws_lambda_function" "example" {
  # Required arguments first
  function_name = var.name
  role          = var.role_arn
  handler       = "index.handler"
  runtime       = "python3.12"
  
  # Optional arguments
  timeout     = 60
  memory_size = 128
  
  # Nested blocks last
  environment {
    variables = {
      KEY = "value"
    }
  }
  
  # Tags last
  tags = {
    Name = var.name
    Environment = var.environment
  }
}

# 2. Outputs after resources
output "function_arn" {
  description = "ARN of the Lambda function"
  value       = aws_lambda_function.example.arn
}
```

#### Naming Conventions

- **Resources**: Use descriptive names: `aws_lambda_function.start_ecs`, not `aws_lambda_function.lambda1`
- **Variables**: Use snake_case: `cluster_name`, not `clusterName`
- **Outputs**: Be descriptive: `lambda_function_arn`, not `arn1`

#### Variables and Outputs

```terraform
# Always include descriptions
variable "cluster_name" {
  description = "Name of the ECS cluster"
  type        = string
}

# Specify types explicitly
variable "enabled" {
  description = "Whether to enable autoscaling"
  type        = bool
  default     = true
}

# Use validation when appropriate
variable "region" {
  description = "AWS region"
  type        = string
  
  validation {
    condition     = can(regex("^[a-z]{2}-[a-z]+-[0-9]{1}$", var.region))
    error_message = "Region must be a valid AWS region (e.g., us-west-2)"
  }
}
```

#### Formatting

```bash
# Always run before committing
terraform fmt -recursive

# Check without modifying
terraform fmt -check -recursive
```

#### Comments

```terraform
# Use comments to explain "why", not "what"

# CloudWatch alarm period set to 30 seconds to balance cost and responsiveness.
# See ADR-008 for rationale.
resource "aws_cloudwatch_metric_alarm" "example" {
  period = 30
}
```

### Python Coding Standards

#### Style Guide

Follow PEP 8 with these specific requirements:

```python
# Imports: standard library, third-party, local
import os
import sys
from datetime import datetime

import boto3

from .utils import helper_function


# Function names: snake_case
def lambda_handler(event, context):
    """
    Entry point for Lambda function.
    
    Args:
        event (dict): Lambda event object
        context (object): Lambda context object
        
    Returns:
        dict: Response with status code and message
    """
    pass


# Constants: UPPER_CASE
MAX_RETRIES = 3
DEFAULT_TIMEOUT = 30


# Classes: PascalCase (if needed in future)
class ECSScaler:
    def __init__(self, cluster_name):
        self.cluster_name = cluster_name
```

#### Error Handling

```python
# Always use try-except for AWS API calls
try:
    response = ecs_client.describe_services(
        cluster=cluster_name,
        services=[service_name]
    )
except ecs_client.exceptions.ServiceNotFoundException:
    logger.error(f"Service {service_name} not found in cluster {cluster_name}")
    return {"statusCode": 404, "message": "Service not found"}
except Exception as e:
    logger.error(f"Unexpected error: {e}")
    return {"statusCode": 500, "message": "Internal error"}
```

#### Logging

```python
import logging

# Configure logging at module level
logger = logging.getLogger()
logger.setLevel(logging.INFO)

# Include context in logs
logger.info(f"Processing queue: {queue_name}")
logger.error(f"Failed to update service {service_name}: {error}")

# Use structured logging for important events
logger.info(
    f"ECS service scaled up: "
    f"cluster={cluster_name}, "
    f"service={service_name}, "
    f"desiredCount=1, "
    f"timestamp={datetime.now().isoformat()}"
)
```

#### Environment Variables

```python
# Get environment variables with defaults
queue_url = os.environ.get('queue_url')
service_name = os.environ.get('service_name')
cluster_name = os.environ.get('cluster_name')

# Validate required variables
if not all([queue_url, service_name, cluster_name]):
    raise ValueError("Missing required environment variables")
```

---

## Testing

### Manual Testing Checklist

Before submitting PR, test:

- [ ] **Terraform Validation**
  ```bash
  terraform fmt -check
  terraform validate
  ```

- [ ] **Terraform Plan**
  ```bash
  terraform workspace select dev-test
  terraform plan -var-file=config.dev.tfvars
  # Verify: No unintended changes
  ```

- [ ] **Lambda Packaging**
  ```bash
  zip start_ecs.zip start_ecs.py
  zip stop_ecs.zip stop_ecs.py
  # Verify: Zips created successfully
  ```

- [ ] **Deployment**
  ```bash
  terraform apply -var-file=config.dev.tfvars
  # Verify: All resources created without errors
  ```

- [ ] **Lambda Execution**
  ```bash
  # Test start Lambda
  aws lambda invoke \
    --function-name dev-test-or-ecs-START \
    --payload '{}' \
    response.json
  
  # Test stop Lambda
  aws lambda invoke \
    --function-name dev-test-or-ecs-STOP \
    --payload '{}' \
    response.json
  
  # Verify: Both execute successfully
  ```

- [ ] **End-to-End Workflow**
  ```bash
  # 1. Set service to 0 tasks
  aws ecs update-service --cluster dev-cluster --service dev-test --desired-count 0
  
  # 2. Send test message to SQS
  aws sqs send-message --queue-url $SQS_URL --message-body "test"
  
  # 3. Wait for EventBridge trigger (up to 60 seconds)
  sleep 60
  
  # 4. Verify service scaled to 1
  aws ecs describe-services --cluster dev-cluster --service dev-test
  
  # 5. Process/delete message
  # 6. Wait for CloudWatch alarm (up to 60 seconds)
  sleep 60
  
  # 7. Verify service scaled to 0
  aws ecs describe-services --cluster dev-cluster --service dev-test
  ```

- [ ] **CloudWatch Logs**
  ```bash
  # Verify logs are clean (no errors)
  aws logs tail /aws/lambda/dev-test-or-ecs-START --since 5m
  aws logs tail /aws/lambda/dev-test-or-ecs-STOP --since 5m
  ```

- [ ] **Cleanup**
  ```bash
  terraform destroy -var-file=config.dev.tfvars
  ```

### Integration Testing

For significant changes, test in a staging environment that mirrors production:

```bash
# Deploy to staging
terraform workspace select staging-service-name
terraform apply -var-file=config.staging.tfvars

# Monitor for 24 hours with real workload
aws logs tail /aws/lambda/staging-service-name-or-ecs-START --follow

# Collect metrics
aws cloudwatch get-metric-statistics \
  --namespace AWS/Lambda \
  --metric-name Invocations \
  --dimensions Name=FunctionName,Value=staging-service-name-or-ecs-START \
  --start-time $(date -u -d '24 hours ago' +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 3600 \
  --statistics Sum
```

---

## Pull Request Checklist

### PR Description Template

```markdown
## Description
Brief description of changes

## Motivation
Why are these changes needed?

## Changes Made
- Change 1
- Change 2
- Change 3

## Testing Performed
- [ ] Terraform validate passed
- [ ] Deployed to dev-test environment
- [ ] Lambda functions executed successfully
- [ ] End-to-end workflow tested
- [ ] Logs reviewed for errors

## Screenshots/Logs
[Attach relevant screenshots or log snippets]

## Related Issues
Closes #123
Relates to #456

## Deployment Notes
Any special considerations for deployment?

## Rollback Plan
How to rollback if issues occur?
```

### Review Checklist

Reviewers should verify:

- [ ] Code follows style guidelines
- [ ] Changes are well-documented
- [ ] No hardcoded credentials or sensitive data
- [ ] Variables have descriptions
- [ ] Outputs are clearly named
- [ ] Error handling is appropriate
- [ ] Logs include sufficient context
- [ ] No unnecessary complexity
- [ ] Breaking changes are documented
- [ ] Tests passed in dev environment

---

## Common Development Tasks

### Add New Configuration Variable

**File: variable.tf**
```terraform
variable "new_setting" {
  description = "Description of what this controls"
  type        = string
  default     = "default-value"
}
```

**File: config.auto.tfvars**
```terraform
new_setting = "production-value"
```

**File: relevant resource file**
```terraform
resource "aws_example" "example" {
  setting = var.new_setting
}
```

**Update documentation:**
- README.md: Configuration Reference section
- ARCHITECTURE.md: Add ADR if significant decision

### Modify Lambda Function Logic

1. **Edit Python file** (start_ecs.py or stop_ecs.py)
2. **Test locally** (if possible with mocked AWS services)
3. **Package**: `zip start_ecs.zip start_ecs.py`
4. **Deploy**: `terraform apply -replace=aws_lambda_function.state_ecs`
5. **Test**: `aws lambda invoke --function-name ...`
6. **Monitor**: `aws logs tail /aws/lambda/...`

### Change Lambda Runtime Version

**Files: lambda_to_start.tf, lambda_to_stop.tf**
```terraform
resource "aws_lambda_function" "state_ecs" {
  runtime = "python3.13"  # Update version
  # ... rest of config
}
```

**Verify Python compatibility:**
```bash
python3.13 start_ecs.py  # Test locally if available
```

**Deploy and test:**
```bash
terraform apply
aws lambda invoke --function-name ... response.json
```

### Adjust Scaling Behavior

**Polling frequency** (schedule_to_start_lambda.tf):
```terraform
schedule_expression = "rate(5 minutes)"  # Change from 1 minute
```

**Alarm threshold** (cloud_watch_to_stop.tf):
```terraform
threshold          = 1  # Change from 0
evaluation_periods = 2  # Change from 1
```

**Start checks** (start_ecs.py):
```python
for i in range(6):  # Change from range(4)
    # ... logic
    if i < 5:
        time.sleep(10)  # Change from 15
```

---

## Documentation Standards

### When to Update Documentation

Update docs when changing:
- Configuration variables → README.md
- Architecture decisions → ARCHITECTURE.md
- Operational procedures → RUNBOOK.md
- Developer workflow → CONTRIBUTING.md (this file)
- Quick commands → QUICKSTART.md

### Documentation Structure

```markdown
# Clear Heading

Brief introduction paragraph.

## Section

Content with **bold** for emphasis, `code` for commands.

### Subsection

Bullet points:
- Item 1
- Item 2

\```bash
# Code blocks with language specified
command --arg value
\```

**Note:** Call out important information.

⚠️ **Warning:** Highlight critical warnings.
```

---

## Release Process

### Versioning

We use semantic versioning: `MAJOR.MINOR.PATCH`

- **MAJOR**: Breaking changes (e.g., variable renamed)
- **MINOR**: New features (backward compatible)
- **PATCH**: Bug fixes

### Creating a Release

1. **Update CHANGELOG.md** (if exists):
   ```markdown
   ## [1.1.0] - 2026-02-12
   
   ### Added
   - Configurable alarm evaluation periods
   
   ### Changed
   - Default Lambda timeout increased to 90 seconds
   
   ### Fixed
   - IAM permission script handles wildcards correctly
   ```

2. **Tag release**:
   ```bash
   git tag -a v1.1.0 -m "Release v1.1.0: Configurable alarm evaluation"
   git push origin v1.1.0
   ```

3. **Create GitHub release** with:
   - Release notes from CHANGELOG
   - Migration guide if breaking changes
   - Rollback instructions

---

## Getting Help

### Questions?

- **Slack**: #devops-help
- **Email**: devops@company-b.com
- **Office Hours**: Tuesdays 2-3pm PST

### Reporting Issues

Use GitHub Issues with template:

```markdown
**Description**
Clear description of the issue

**Steps to Reproduce**
1. Step 1
2. Step 2
3. Step 3

**Expected Behavior**
What should happen

**Actual Behavior**
What actually happens

**Environment**
- Terraform version:
- AWS region:
- ECS cluster:

**Logs**
\```
Relevant log snippets
\```
```

---

## Code of Conduct

- Be respectful and inclusive
- Provide constructive feedback
- Focus on the code, not the person
- Help others learn and grow
- Keep discussions professional

---

## Thank You!

Your contributions make this project better. We appreciate your time and effort! 🎉

---

## 🧑‍💻 Author

*Md. Sarowar Alam*  
Lead DevOps Engineer, Hogarth Worldwide  
📧 Email: sarowar@hotmail.com  
🔗 LinkedIn: https://www.linkedin.com/in/sarowar/

---
