{ lib, ... }:

{
  provider.cloudflare = { };

  provider.tailscale = {
    # The pre-merge plan passes TF_VAR_tailscale_readonly and asks only for the
    # read scopes; an apply leaves it false and takes the write client's scopes.
    scopes = lib.tf.ref "var.tailscale_readonly ? local.tailscale_plan_scopes : null";
  };

  variable.tailscale_readonly = {
    type = "bool";
    default = false;
    description = "Ask the Tailscale provider for the read-only scope set in local.tailscale_plan_scopes. The pre-merge plan sets it from TF_VAR_tailscale_readonly; an apply leaves it false.";
  };

  locals.tailscale_plan_scopes = [
    "policy_file:read"
    "devices:core:read"
    "devices:posture_attributes:read"
    "services:read"
  ];
}
