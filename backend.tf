terraform {
  backend "s3" {    
    bucket = "tfstate-bucket-123"
    workspace_key_prefix = "zero-ecs-prod"
    key = "prod/ecs-zero.tfstate"
    region = "us-west-2"       
  }
}
