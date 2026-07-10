# CI/CD notes for PlugNMeet install alongside Zen Leader

Production image must be the **silentlamp / zenleader fork**, not `mynaparrot/plugnmeet-server`.

- Compose default: `${DOCKER_REGISTRY:-lain4504}/plugnmeet-server:zenleader`
- GitHub Actions: `plugNmeet-server` workflow `deploy-zenleader.yml` on branch `zenleader/dev`
- VPS helper: `/home/dev/zen-leader/scripts/ci-deploy-plugnmeet.sh`

Alongside-nginx install scripts in this repo (`install-alongside-nginx.sh`, `pnm-*.sh`) remain for first-time VPS bootstrap only.
