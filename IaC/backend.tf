# State lives in Cloudflare R2 (S3-compatible). Credentials come from
# secrets/<env>.env (AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY, injected by the
# Makefile) and the state key per env is passed by `make init`
# (-backend-config="key=<env>.tfstate").
terraform {
  backend "s3" {
    bucket = "tofu-backend"
    key    = "beijns.tfstate"
    region = "auto"
    endpoints = {
      s3 = "https://c0db5dc32f1db81ba1066dcce2f177ca.r2.cloudflarestorage.com"
    }
    # Native locking via conditional writes; R2 supports If-None-Match on PutObject.
    use_lockfile = true

    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
    use_path_style              = true
  }
}
