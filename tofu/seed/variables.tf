variable "state_passphrase" {
  description = "Passphrase for the encrypted state. Set as TF_VAR_state_passphrase by secretspec."
  type        = string
  sensitive   = true
}
