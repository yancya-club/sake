module "sqlql" {
  source               = "github.com/sqlql/sqlql//terraform/cloudflare"
  app_name             = var.app_name
  account_id           = var.account_id
  external_db_provider = "neon"
  external_pg_host     = var.external_pg_host
  external_pg_database = var.external_pg_database
  external_pg_password = var.external_pg_password
  cdc_mode             = "pg_notify"
}
