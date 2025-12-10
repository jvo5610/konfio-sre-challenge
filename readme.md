# SRE Technical Challenge

**Arquitectura asumida**
- ALB → ECS Fargate → Aurora PostgreSQL Multi-AZ
- Logs en CloudWatch Logs, métricas en CloudWatch Metrics
- Endpoint crítico: `POST /loan/apply`
- Servicio interno de scoring → proveedor externo de scoring
- Identidad/autenticación (Cognito)
- Multi-account AWS por entorno; foco en **prod**

---

# Parte 1 — SLIs/SLOs, O11y y Alertas

## 1) SLIs y SLOs — Propuestos: 5
Buscamos cubrir:
- experiencia de usuario
- fallas del sistema
- degradacion
- dependencias externas
- indicador de negocio

---

### SLI 1 — Exito del flujo (`/loan/apply`)
- **Cálculo**
  - `success_rate = 1 - (target_5xx / request_count)`
- **Fuente (CloudWatch / ALB)**
  - `RequestCount`, `HTTPCode_Target_5XX_Count`
- **Incluye / Excluye**
  - Incluye: prod
  - Excluye: health checks, 4XX
- **SLO inicial**
  - `success_rate ≥ 99.9%` mensual (expresado en % para facilitar legibilidad)

---

### SLI 2 — Latencia p95 del flujo (`/loan/apply`)
- **Cálculo**
  - `p95_latency = p95(TargetResponseTime)`
- **Fuente (CloudWatch / ALB)**
  - `TargetResponseTime`
- **Incluye / Excluye**
  - Incluye: prod
  - Excluye: health checks
- **SLO inicial**
  - `p95_latency ≤ 1200ms` mensual

---

### SLI 3 — Error rate 5xx del flujo (`/loan/apply`)
- **Cálculo**
  - `error_rate = target_5xx / request_count`
- **Fuente (CloudWatch / ALB)**
  - `RequestCount`, `HTTPCode_Target_5XX_Count`
- **Incluye / Excluye**
  - Incluye: prod
  - Excluye: health checks
- **SLO inicial**
  - `error_rate ≤ 0.005` mensual

---

### SLI 4 — Salud del proveedor externo de scoring
Deberiamos instrumentar del servicio interno de scoring usando EMF o metric filters desde logs JSON

**Scope**
- Incluye: prod, llamadas disparadas por `flow = loan_apply`
- Excluye: otras llamadas no asociadas al flujo

#### SLI 4.1 — Timeout rate scoring
- `scoring_timeout_rate = scoring_timeouts / scoring_requests`
- **SLO inicial:** `≤ 0.01`

#### SLI 4.2 — 5xx rate scoring
- `scoring_5xx_rate = scoring_5xx / scoring_requests`
- **SLO inicial:** `≤ 0.005`

#### SLI 4.3 — Latencia p95 scoring
- `scoring_p95 = p95(scoring_duration_ms)`
- **SLO inicial:** `≤ 800ms`

---

### SLI 5 — Completion rate
- **Cálculo**
  - `completion_rate = loan_completed / loan_started`
- **Fuente**
  - métricas custom: EMF o metric filters desde logs JSON
- **Incluye / Excluye**
  - Incluye: prod, `flow = loan_apply`
  - Excluye: health checks
- **SLO inicial:** `>= 0.70` (A revisar con valores estacionales)

---

## 2) Estrategia de Observabilidad

### 2.1 Métricas

#### Métricas nativas CloudWatch

**ALB**
- `RequestCount`
- `HTTPCode_Target_4XX_Count`
- `HTTPCode_Target_5XX_Count`
- `TargetResponseTime`

**ECS**
- `CPUUtilization`
- `MemoryUtilization`
- `RunningTaskCount`
- `HealthyHostCount`

**Aurora**
- `DatabaseConnections`
- `DBLoad`

---

#### Métricas custom (EMF o metric filters desde logs JSON)

**A) Scoring (SLI 4.x)**
- `scoring_requests` (Count)
- `scoring_timeouts` (Count)
- `scoring_5xx` (Count)
- `scoring_duration_ms` (Milliseconds)
- `scoring_retry_count` (Count)

**B) Completion rate (SLI 5)**
- `loan_started` (Count)
- `loan_completed` (Count)

**C) Aurora**
- `aurora_connection_error` (count)

---

### 2.2 Logs estructurados (CloudWatch Logs)

**Formato:** JSON estructurado

**Campos mínimos recomendados**
- `ts`, `level`, `service`, `env`, `version`, `event`
- `route`, `method`, `status`,
- `correlation_id`,
- `flow`
- `duration_ms`

**Correlación**
- `x-correlation-id` generado al inicio y propagado entre servicios.

#### Logs para habilitar SLIs de scoring
En el servicio interno de scoring:
- `event`: `"scoring_call"`
- `result`: `"success" | "timeout" | "5xx" | "4xx" | "error"`
- `duration_ms`
- `retry_count`
- `flow`: `"loan_apply"`
- `correlation_id`
- `env`

#### Logs para habilitar completion rate
En el servicio loan:
- `event: "loan_started"`
- `event: "loan_completed"`
- `flow: "loan_apply"`
- `env`

---

### 2.3 Trazas (X-Ray para modo debug)
Uso X-Ray principalmente para reducir MTTR cuando:
1) sube p95 y necesito identificar dónde se va el tiempo
2) sospecho retries/timeouts y necesito evidencia de tiempos por llamada
3) logs no alcanzan para aislar la causa

Spans:
- `loan_apply_handler`
- `call_scoring` (attempts, retry_count, timeout, status_code)
- `query_aurora` (pool_wait_ms, query_time_ms)
- `call_identity`

---

### 2.4 Dashboards
**Dashboard 1 — Salud de flow**
- `loan_started`, `loan_completed`, `completion_rate`
- `p95(TargetResponseTime)`

**Dashboard 2 — Salud de servicios**
- requests/min, `5xx_rate`, `p95`
- `4xx_rate` (para validar problemas en auth o contrato de API)

**Dashboard 3 — Dependencias**
- scoring: `scoring_timeout_rate`, `scoring_5xx_rate`, `scoring_p95`, `scoring_retry_count`
- aurora: `DatabaseConnections`, `DBLoad`, `aurora_connection_errors`

---

## 3) Alertas

### 3.1 Alertas tempranas (Slack)
1) **Degradación de servicio**
- `p95(TargetResponseTime) > 1500ms` por 10 min → Slack

2) **Degradación proveedor Scoring**
- `scoring_timeout_rate > 0.01` o `scoring_p95 > 1000ms` por 10 min → Slack

3) **DB cerca de límites**
- `DatabaseConnections > 80% del total` por 10 min → Slack

4) **Spike de 4xx (posible auth/contrato)**
- `4xx_rate > X%` por 10 min → Slack (umbral a calibrar con valores estacionales)

5) **Retry pressure en scoring**
- recomendado: `retry_2plus_rate = count(retry_count>=2) / scoring_requests`
- alerta si supera umbral sostenido por 10 min (umbral a calibrar con valores estacionales)

---

### 3.2 P1 (PagerDuty + war-room)

#### P1.1 — Impacto de negocio
**Paginamos solo por caída confirmada por volumen + indicador tecnico:**
- `completion_rate < 0.7` por 15 min  
**y**
- `loan_started >= N` en esa ventana (umbral a calibrar con valores estacionales)
**y**
- al menos 1 indicador tecnico:
  - `p95(TargetResponseTime) > 1500ms` por 15 min **o**
  - `5xx_rate > 0.01` por 15 min **o**
  - `scoring_timeout_rate > 0.01` por 15 min

#### P1.2 — Impacto severo técnico 
- `error_rate > 0.02` por 5 min **y** `error_rate > 0.02` por 60 min → PagerDuty

#### P1.3 — Servicio caído
- `HealthyHostCount == 0` → PagerDuty

---

### 3.3 P2 (Slack + ticket)
- p95 alto sostenido: `p95(TargetResponseTime) > 1500ms` por 60 min **sin** cumplir condición P1.1
- retries altos sostenidos (según `retry_2plus_rate`) por 30–60 min **sin** cumplir condición P1.1

**Escalamiento a P1**
- si se cumple P1.1 o P1.2

---

### 3.4 Evitar alert fatigue
- alarmas compuestas: paginamos solo por combinación (impacto de negocio + indicador tecnico)
- supresión controlada en deploys para alertas tempranas. No se pueden suprimir indicadores de impacto severos (error_rate, completion) 

---

## 4) Gestión de SLOs
**Tier-1**
- `5xx_rate ≤ 0.5%` mensual
- `p95 ≤ 1200ms` mensual

**Monitoreo**
- dashboard SLO (objetivo vs observado mensual)
- vista por ventanas de tienpo (5m/h) para ver degradacion sostenida y evitar spikes

**Cadencia de revision**
- semanal: SRE + Dev lead → acciones concretas, ticket definido y owner
- mensual: SRE + Producto + Dev lead → trade-off fiabilidad vs releases

**Si el SLO se incumple recurrentemente**
1) **Resiliencia scoring**
- timeouts estrictos
- retries con backoff + jitter + límite de attempts
- circuit breaker
- degradación controlada (ej: partial feature si es viable)

2) **Deploy safety**
- canary / blue-green en ECS
- auto-rollback por alarmas (p95/5xx)
- change review obligatorio para cambios en retries/timeouts

3) **DB**
- pool sizing
- optimización de queries, locks, índices
- queries timeouts

4) **Observabilidad**
- estandarizar métricas mínimas para endpoints Tier-1 (incluye `retry_count` en flujo de scoring)

---

# Parte 2 — Incidente & Postmortem

## 1) Análisis durante el incidente (primeros 30–60 min en AWS) — Qué haría yo

### Metas
1) Confirmar impacto real (usuarios/negocio) y severidad.
2) Revisar impacto.
3) Aislar causa probable (app vs dependencias externas vs persistencia).
4) Mitigar rápido para bajar impacto, aunque el diagnóstico no esté cerrado.

---

### a. Declarar incidente
- Abro channel/war-room.
- Defino severidad probable:
  - P1 ya que hay evidencia de impacto en usuarios/negocio

---

### b. Confirmar impacto
**Paneles**
- Dashboard de negocio/producto: completion / aprobaciones / conversión del flujo.
- Métricas de volumen ALB: `RequestCount` y tasa de éxito/errores para asegurar que el cambio es real y no ruido.

**Salida**
- Impacto confirmado y severidad final.
- Notifico a usuarios incidente para disminuir amplificación.

---

### c. Síntomas tecnicos
**Paneles**
- Dashboard de servicio loan o CloudWatch Metric explorer ALB.

**Métricas clave (ALB)**
- `RequestCount` (cuánto tráfico)
- `HTTPCode_Target_5XX_Count` (cuántas requests fallan)
- `TargetResponseTime` (latencia de upstream)
- `HealthyHostCount` (caída total/parcial en backend)

**Reviso alcance**
- `5xx_rate = target_5xx / request_count`
- p95 TargetResponseTime

---

### d. Loan service y dependencias para aislar causa 
**Paneles**
- Dashboard de scoring si existe.
- CloudWatch Logs de loan backend y de scoring.

**Busco:**
- Errores hacia proveedor externo.
- Timeouts hacia el proveedor.

**Métricas clave si existen, sino logs**
- `scoring_requests`
- `scoring_timeout_rate`
- `scoring_5xx_rate`
- `scoring_p95`

**Salida**
- Problema parece dominado por scoring externo.

---

### e. RDS
**Paneles**
- CloudWatch RDS/Performance insights

**Métricas clave**
- `DatabaseConnections`
- `DBLoad`

**Busco:**
- Si los errores hacia root cause o síntomas del incidente por cascada.
- Si hay saturación por aumento de latencia/threads bloqueados.

---

### f. Cambios recientes
**Paneles**
- ECS Service events / deployment history
- Cambios recientes

**Busco:**
- Correlación temporal con deploy en scoring interno.
- Cambio de configuración de retries/timeouts.

**Acciones de mitigación por prioridad**
1) **Reducir impacto al usuario**:
   - degradacion controlada, fail fast en servicio externo.
   - limitar concurrencia hacia scoring.
2) **Coordinar con proveedor externo**:
   - notificación y status.
3) **Rollback** del scoring interno si hubo deploy reciente.
4) **Hotfix de retries** (si rollback no es viable):
   - bajar max retries
   - backoff

- Es preferible volver a estado estable rápido antes de tener un diagnostico definitivo.

---

### Hipótesis
1) **Retry storm** por cambio en scoring interno (más retries sin backoff adecuado) ⇒ se amplifica la degradación del proveedor ⇒ sube p95 y aparecen timeouts/5xx.  
2) Proveedor externo degradado por sí mismo, pero la política de retries lo convierte en incidente mayor.  
3) RDS afectada como cascada (timeouts/colas/pool), no necesariamente causa primaria.

---

### Qué comunico en el war-room
- Impacto negocio: completion / aprobados-min
- Blast radius: RequestCount + 5xx_rate
- Síntoma: p95 `/loan/apply`
- Causa probable: scoring timeout/5xx/retry storm
- Mitigación en curso: rollback/hotfix

---

## 2) Root cause
Deploy nocturno del scoring interno cambió política de retries → retry storm → degradación del proveedor externo → aumento de latencia/timeouts → cascada a backend y RDS.

**Factores contribuyentes**
- sin circuit breaker
- sin canary/auto-rollback
- sin pruebas de resiliencia con proveedor degradado
- observabilidad insuficiente (no existian metricas de retries count)

---

## 3) Postmortem

### Resumen ejecutivo
Durante la mañana, ventas reportó una caida en la finalización de creditos, a partir de esto se observo que los clientes tardaban mucho en completar la solicitud y algunos no lograban finalizar el proceso. Esto impactó directamente el flujo de originación: cayó la tasa de finalización y se observó una caída en créditos aprobados por minuto.

### Impacto (duración, alcance, síntomas observados)
- **Inicio del impacto percibido por negocio:** ~09:00, con caída de ~40% en la tasa de finalización en la última hora. 
- **Impacto en producto:** ~09:10, caída en créditos aprobados por minuto. 
- **Degradación técnica visible:** ~09:15, la latencia p95 de `/loan/apply` sube de ~500ms a ~4–5s.
- **Duración aproximada hasta mitigación:** ~60 min (desde ~09:00 hasta ~10:00).
- **Alcance:** degradación del flujo de originación (latencia alta + fallas intermitentes), con errores hacia dependencia externa y síntomas secundarios en RDS.

### Línea de tiempo
- **09:00** — Ventas observa caída ~40% de finalización del flujo (última hora). 
- **09:10** — Dashboard de producto muestra caída en créditos aprobados/min. 
- **09:15** — En CloudWatch: p95 `/loan/apply` sube ~500ms → ~4–5s; 5xx intermitentes hacia proveedor externo de scoring.
- **09:25** — En logs backend: timeouts hacia proveedor externo; algunos errores de conexión hacia Aurora PostgreSQL.
- **09:40** — Se detecta deploy nocturno del scoring interno que cambió política de retries (más reintentos, sin backoff adecuado).
- **10:00** — Mitigación: rollback del scoring en ECS + ajuste de retries; baja latencia y el flujo vuelve a niveles normales.

### Causa raíz
Deploy nocturno del servicio interno de scoring modificó la política de reintentos hacia el proveedor externo (más retries, sin backoff adecuado), lo que contribuyó a degradación del proveedor y elevó latencia/timeouts en el flujo.

### Factores contribuyentes
- sin circuit breaker
- sin canary/auto-rollback
- sin pruebas de resiliencia con proveedor degradado
- observabilidad insuficiente (no existian metricas de retries count)

### Acciones correctivas (corto plazo)
**Rollback/hotfix** del scoring interno:
   - límite de attempts
   - backoff + jitter
   - timeouts estrictos (fail-fast)
**Alarmas adicionales**
   - `scoring_timeout_rate`, `scoring_p95`
   - `retry_2plus_rate` (o similar)
   - `aurora_connection_errors_total`
**Runbook**
   - checklist: “p95 sube → revisar scoring timeout/retry → evaluar rollback → activar mitigación”

### Acciones preventivas (mediano y largo plazo)
**Arquitectura / resiliencia**
- Circuit breaker para evitar retry storm.
- Estrategia de degradación controlada definida con negocio:
  - fail-fast, partial feature.

**Deploy process**
- Canary/blue-green en ECS con auto-rollback manejado por:
  - p95, 5xx_rate y condición de impacto (completion + volumen + indicador tecnico).
- Gestion de cambios obligatorio para cambios de retries/timeouts a dependencias externas.

**Observabilidad**
- Estándar mínimo para dependencias externas:
  - métricas: latency, timeout_rate, 5xx_rate, retry count
- Trazas (X-Ray/Otel) listas para activarse en incidentes de latencia para aislar dónde se va el tiempo de request.

### Aprendizajes
El incidente fue dado por la combinación de:
- una dependencia externa con comportamiento degradado
- un cambio de retries que amplificó el problema
- y la falta de guardrails (circuit breaker, canary/rollback, observabilidad específica).
La mejora deberia ser diseñar el sistema para que falle de forma segura y detectar patrones de amplificación de errores temprano.

---

## 4) Mejoras post-incidente
**Observabilidad**
1) `scoring_retry_count` y `scoring_duration_ms` obligatorias en dependencias externas
2) dashboard de dependencias (scoring + DB)
3) trazas listas para activarse en `/loan/apply`

**Proceso**
1) deploy seguro con canary/blue-green + rollback automático por indicadores criticos
2) change review obligatorio para cambios en retries/timeouts a proveedores externos
3) pruebas de resiliencia con proveedor degradado