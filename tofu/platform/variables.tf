variable "state_passphrase" {
  description = "Passphrase for this root's encrypted state. Set as TF_VAR_state_passphrase."
  type        = string
  sensitive   = true
}

variable "cluster_state_passphrase" {
  description = "cluster's state passphrase, to read its outputs. Set as TF_VAR_cluster_state_passphrase."
  type        = string
  sensitive   = true
}
