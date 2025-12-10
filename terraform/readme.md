# ALB CloudWatch Observability Module

Este módulo crea observabilidad para ALB usando CloudWatch, con configuracion vía YAML y populacion de inputs desde remote states S3.

Crea:
- Alarma de **5xx rate (%)**
- Alarma de **latencia p95 (ms)**
- (Opcional) Dashboard

---

## Por qué estas decisiones

### 1) YAML como contrato simple de configuración
**Decisión:** toda la configuración sale de `yamldecode(file(config_path))`.

**Por qué:**
- Los YAML los puede editar alguien que **no sabe Terraform** (o no necesita saberlo).
- Evita PRs con hcl tocando lógica y mejora gobernanza sobre modulos de terraform. A escala, lo que buscamos es: ajustar thresholds, no cambiar código.
- Es fácil de orquestar con scripts/plantillas (`yq`, `helm template`, `jinja`, CI), por ejemplo:
  - generar un YAML por servicio desde un catálogo
  - aplicar defaults por tier (tier1/tier2) sin duplicar HCL

### 2) Inputs/outputs desde remote state para wiring automático
**Decisión:** `alb_arn_suffix` y `target_group_arn_suffix` se obtienen desde `terraform_remote_state` (fallback a YAML directo si es necesario hardcodearlo).

**Por qué:**
- El ALB/TG deben existir como **recursos Terraform en otro stack**.
- La observabilidad no debería “adivinar” nombres, ARNs o tags: consume outputs estables que no rompen si recursos son recreados.
- Te permite separar responsabilidades:
  - equipo de plataforma: crea ALB/TG y exporta outputs
  - equipo SRE/obs: despliega alarmas/dashboards leyendo esos outputs.

**Requisito:** el stack del ALB debe exportar:
```hcl
output "lb_arn_suffix" { value = aws_lb.this.arn_suffix }
output "tg_arn_suffix" { value = aws_lb_target_group.this.arn_suffix }
