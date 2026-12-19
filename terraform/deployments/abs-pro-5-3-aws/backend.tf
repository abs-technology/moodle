# Sinh tự động bởi scripts/tf-deployments.sh. Một bucket cho đúng deployment này,
# cùng region với VM. Tên: tf_state_bucket / TF_STATE_BUCKET / absi-moodle-tfstate-<name>.
terraform {
  backend "s3" {
    bucket       = "absi-moodle-tfstate-abs-pro-5-3-aws"
    key          = "terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
