module "alb_obs" {
  source      = "./alb_cw_observability"
  config_path = "./config.yaml"
}