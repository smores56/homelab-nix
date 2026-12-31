{ estate, ... }:

{
  terraform = {
    required_version = ">= 1.10.0";

    required_providers = {
      cloudflare = {
        source = "cloudflare/cloudflare";
        version = "~> 5.30.0";
      };
      tailscale = {
        source = "tailscale/tailscale";
        version = "~> 0.30.0";
      };
    };

    backend.s3 = {
      bucket = "homelab-tofu-state";
      key = "cloudflare/terraform.tfstate";
      region = "auto";

      endpoints = {
        s3 = "https://${estate.accountId}.r2.cloudflarestorage.com";
      };

      # R2 implements the object API, not the account API.
      skip_credentials_validation = true;
      skip_region_validation = true;
      skip_requesting_account_id = true;
      skip_metadata_api_check = true;
      skip_s3_checksum = true;
      use_path_style = true;
    };
  };
}
