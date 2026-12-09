variable "app_name" {
  type    = string
  default = "sake-yancya-club"
}
variable "account_id" {
  type = string
}
variable "external_pg_host" {
  type = string
}
variable "external_pg_database" {
  type = string
}
variable "external_pg_password" {
  type      = string
  sensitive = true
}
