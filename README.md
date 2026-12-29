# pipelines-actions

Workflows reutilizables de GitHub Actions del pipeline DevSecOps de Simón Movilidad.
**Aquí solo vive la orquestación de Actions**: qué jobs existen y en qué runner corren.
Los motores, las reglas, el Quality Gate, los PDF y el Excel viven en
[`DevSecOpsSM/pipelines-scripts`](https://github.com/DevSecOpsSM/pipelines-scripts) y son
los mismos que ejecuta Jenkins (repo `pipelines-jenkins`): por eso los dos pipelines
detectan lo mismo y entregan los mismos reportes.

## Los tres repositorios

| Repositorio | Qué contiene | Quién lo usa |
|---|---|---|
| `pipelines-actions` (este) | Workflows `sec-*.yml`, el orquestador `sec-pipeline.yml` y el caller de ejemplo | GitHub Actions |
| `pipelines-jenkins` | `pipeline.groovy` y el stub que se pega en cada job | Jenkins |
| `pipelines-scripts` | Scanners (`run_<motor>.sh`), PDF, JSON/SARIF, Excel, Quality Gate, `config/` y `versions.env` | Los dos |

Dos números: el tag de `pipelines-actions` (workflows, hoy `v2.0.1`) y el de `pipelines-scripts` (motores, hoy `v2.0.5`); `scripts-ref` elige el segundo.
Los workflows lo reciben en `scripts-ref`; Jenkins lo fija en `scripts.version`.

## Workflows

| Workflow | Motores (jobs) | Aplica |
|---|---|---|
| `sec-hooks.yml` | pre-commit | siempre (fuera del Quality Gate) |
| `sec-secrets.yml` | Gitleaks | siempre |
| `sec-sast.yml` | Semgrep | siempre |
| `sec-sca.yml` | Trivy · Dependency-Check · govulncheck | Trivy siempre; DC si hay Java/.NET; govulncheck si hay `go.mod` |
| `sec-containers.yml` | KICS · Hadolint | si hay Dockerfile, compose, Kubernetes, Helm o Terraform |
| `sec-iac-terraform.yml` | Checkov · TFLint | solo si hay `.tf` (si no, comentar el job) |
| `sec-sonarqube.yml` | SonarQube | siempre (runner self-hosted) |
| `sec-consolidar.yml` | — | último job: PDF por motor, Quality Gate, JSON/SARIF y Excel |
| `sec-defectdojo-upload.yml` | — | opcional: sube los JSON a DefectDojo |

Un motor que no aplica al repo no genera archivos. Cada job sube su carpeta parcial como
artifact `sm-partial-*`; `sec-consolidar.yml` las junta y deja:

```
{Repo}_Cybersecurity_Reports_{CODE}/
├── {Repo}_Json_{CODE}/                  un JSON por motor
├── {Repo}_Sarif_{CODE}/                 SARIF de los motores que lo emiten
├── {Repo}_Reports_{CODE}/               un PDF por motor (solo los que corrieron)
├── {Repo}_Quality_Gate_{CODE}.json
└── {Repo}_vulnerability_Report_{CODE}.xlsx   (Resumen · Hallazgos · Code Smells)
```

`{CODE}` = `CYBER-{SIGLAS_REPO}-{run_number}`. El Quality Gate aplica la tabla CVSSv3
institucional: Crítica, Alta y Media > 0 bloquean; Baja > 20; Informativa > 50. Solo
cuentan vulnerabilidades reales (SonarQube: vulnerabilidades y hotspots); bugs y code
smells van aparte y la cobertura nunca aplica.

## Cómo usar en un repositorio

Copie [examples/seguridad.yml](examples/seguridad.yml) a `.github/workflows/seguridad.yml`
y comente los jobs que el repo no necesita (por ejemplo `iac` si no tiene Terraform).
Todos los `@v2.0.1` y `scripts-ref` deben ser el mismo tag.

## Modelo de ramas

Este repo sigue el branch model estándar del equipo DevOps de SIMON. Cambios
nuevos llegan vía `feature/*` o `fix/*` y avanzan en línea recta:

```
feature/*  ─┐
fix/*      ─┴──▶ develop ──▶ uat ──▶ main
                  (integ)    (stage)   (prod / consumido por los repos cliente)
```

| Rama destino | Acepta PRs solo desde |
|--------------|-----------------------|
| `main` | `uat` |
| `uat` | `develop` |
| `develop` | `feature/*` o `fix/*` |

El workflow [`validate-pr-source.yml`](.github/workflows/validate-pr-source.yml)
enforce este modelo automáticamente. Cualquier PR con source inválido es
rechazado con un comentario explicativo.

Los repos consumidores referencian este repo con `@main` (versión rolling) o
`@vX.Y.Z` (versión pinned) — el ref **siempre** debe apuntar a un commit
mergeado en `main`.

## Cómo contribuir

Antes de abrir un PR:

1. Lee [CONTRIBUTING.md](CONTRIBUTING.md) — convenciones de commit
   (Conventional Commits), flujo de ramas, reglas inquebrantables.
2. Instala los hooks locales:
   ```bash
   pip install pre-commit
   pre-commit install
   ```
3. Abre el PR contra `develop` desde una rama `feature/*` o `fix/*`.

Toda PR pasa por:
- ✅ `validate-pr-source` — enforce del branch model
- ✅ Revisión de [CODEOWNERS](.github/CODEOWNERS)
- ✅ Checks de actionlint + yamllint (vía pre-commit)

> El triage de hallazgos, la allowlist central de Gitleaks y la verificación de autorización por
> middleware (Semgrep) se documentan en `pipelines-scripts` (`docs/triage.md`), porque esa lógica
> vive allí y es la misma para Jenkins y Actions.

## Configuración de la organización GitHub (pasos únicos)

Estos pasos se realizan **una sola vez** por el administrador de la organización:

### 1. Configurar este repositorio como "Internal"

```
GitHub → MiOrg/pipelines-actions → Settings → General
→ Change repository visibility → Internal
```

Esto permite que cualquier repositorio de la organización acceda a los workflows
usando el GITHUB_TOKEN estándar, sin tokens adicionales.

### 2. Habilitar el uso de workflows reutilizables entre repositorios

```
GitHub → MiOrg (Organización) → Settings → Actions → General
→ "Allow all actions and reusable workflows"
  O bien: "Allow MiOrg, and select non-MiOrg, actions and reusable workflows"
  y añadir: MiOrg/pipelines-actions
```

### 3. (Recomendado) Registrar NVD_API_KEY como secreto organizacional

El API Key de NVD es gratuito y elimina el rate-limit que causaba el timeout de 6h en Dependency-Check.

```
1. Registrarse en: https://nvd.nist.gov/developers/request-an-api-key
2. GitHub → MiOrg → Settings → Secrets and variables → Actions
   → New organization secret → Nombre: NVD_API_KEY
   → Repository access: All repositories
```

Una vez configurado, todos los repositorios pueden usar:
```yaml
secrets:
  NVD_API_KEY: ${{ secrets.NVD_API_KEY }}
```

### 4. (Opcional) Permisos de GITHUB_TOKEN

Si los repositorios son privados y hay problemas de acceso:

```
GitHub → MiOrg → Settings → Actions → General
→ Workflow permissions → "Read repository contents and packages permissions"
```

Esto es suficiente para workflows reutilizables con repositorios Internal.

### 5. (Obligatorio) Exigir revisión de CODEOWNERS en `main`

[CODEOWNERS](.github/CODEOWNERS) protege la allowlist central de Gitleaks
(`config/gitleaks.toml`) y los scripts que deciden qué hallazgos dejan de
contar en el gate. **Sin esta protección activa, CODEOWNERS solo sugiere
revisores y no bloquea nada.**

```
GitHub → MiOrg/pipelines-actions → Settings → Branches (o Rules → Rulesets)
→ regla de protección de main
→ ✅ Require a pull request before merging
→ ✅ Require review from Code Owners
```

Verificación: abrir un PR que toque `config/gitleaks.toml` y confirmar que
GitHub pide la aprobación del owner antes de permitir el merge.

---

**Equipo Cybersecurity** · Simon Movilidad

## Base NVD compartida (Dependency-Check)

`sec-nvd-db.yml` corre cada día a las 06:00 UTC: parte de la semilla anterior, aplica solo las
diferencias de la NVD y publica `ghcr.io/<org>/nvd-seed:dc-<versión>`. Cada escaneo de Actions la
baja si su volumen está vacío (1-2 min) en lugar de crear la NVD de cero. Jenkins no la necesita:
su volumen `owasp_db_data` persiste en la instancia y Dependency-Check lo actualiza en cada uso.

Primera vez: ejecutar el workflow a mano (Actions → "NVD DB (semilla diaria)" → Run workflow) y,
en Packages → `nvd-seed` → Package settings, dejar la visibilidad en **Public** (GHCR crea los
paquetes privados). Si la semilla no existe, el motor descarga la NVD completa (lento, pero funciona).

## Migrar a otra organización

El nombre de la organización solo está fijo en las referencias `uses:` (GitHub no permite
expresiones ahí): `sec-pipeline.yml` y `examples/seguridad.yml`. Reemplazar `DevSecOpsSM/` por la
nueva organización en esos dos archivos, y en AWS ampliar la condición `sub` del rol
`gha-secrets-reader` con el nombre y el ID inmutable de la nueva organización. Jenkins: variable
global `SM_GH_ORG` y `GH_ORG` en el stub. `mirror-repo`: variable `MIRROR_ORG`. El resto
(checkout de pipelines-scripts, ruta de la semilla NVD) usa la organización de quien llama.

## Runner de SonarQube (Actions)

SonarQube vive en una red privada, así que su job (`sec-sonarqube.yml`) corre en un runner
self-hosted con visibilidad del servidor, Docker y AWS CLI. Se activa por repo con
`sonarqube: true` en el `seguridad.yml`; la etiqueta (`runner-label`, por defecto `sonar-appsec`)
y la URL (`sonar-host-url`) son parámetros, no están ligadas a ningún host.

Instalación, en el host que ve el servidor (como root; idempotente):

```bash
ORG=<organización> RUNNER_TOKEN=<token de registro> bash tools/install-runner.sh
```

El script crea un usuario dedicado sin sudo (grupo `docker`), descarga el runner oficial verificando
su SHA-256, lo registra en la organización con la etiqueta y lo deja como servicio de systemd.
Para **migrar de organización**: generar un token en la nueva org y volver a ejecutar el mismo
comando con el nuevo `ORG`; el script reemplaza el registro anterior. En el grupo de runners debe
quedar desmarcado "Allow public repositories", y no se usa `pull_request` de forks.
