variable "state_passphrase" {
  description = "Passphrase for the encrypted state. Set as TF_VAR_state_passphrase."
  type        = string
  sensitive   = true
}
