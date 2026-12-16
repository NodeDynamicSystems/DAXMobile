"""Gateway settings, read from environment variables (see .env.example)."""
import os
from dataclasses import dataclass


def _bool(name: str, default: bool) -> bool:
    raw = os.getenv(name)
    if raw is None or raw == "":
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


@dataclass(frozen=True)
class Settings:
    api_token: str
    proxmox_url: str
    proxmox_token_id: str
    proxmox_token_secret: str
    proxmox_verify_tls: bool
    kuma_url: str
    kuma_api_key: str
    kuma_webhook_secret: str
    llm_base_url: str
    llm_model: str
    llm_api_key: str
    ntfy_url: str
    ntfy_token: str
    data_dir: str
    assistant_name: str
    ha_url: str
    ha_token: str
    ha_verify_tls: bool
    frigate_url: str
    frigate_verify_tls: bool
    dashboard_url: str
    dashboard_verify_tls: bool
    links_file: str
    briefing_time: str
    backup_dir: str
    backup_keep: int
    backup_time: str

    @property
    def proxmox_enabled(self) -> bool:
        return bool(self.proxmox_url and self.proxmox_token_id and self.proxmox_token_secret)

    @property
    def kuma_enabled(self) -> bool:
        return bool(self.kuma_url)

    @property
    def llm_enabled(self) -> bool:
        return bool(self.llm_base_url and self.llm_model)


def load() -> Settings:
    token = os.getenv("DAX_API_TOKEN", "")
    if len(token) < 24:
        raise SystemExit("DAX_API_TOKEN must be set to a random string of at least 24 characters.")
    return Settings(
        api_token=token,
        proxmox_url=os.getenv("PROXMOX_URL", "").rstrip("/"),
        proxmox_token_id=os.getenv("PROXMOX_TOKEN_ID", ""),
        proxmox_token_secret=os.getenv("PROXMOX_TOKEN_SECRET", ""),
        proxmox_verify_tls=_bool("PROXMOX_VERIFY_TLS", False),
        kuma_url=os.getenv("KUMA_URL", "").rstrip("/"),
        kuma_api_key=os.getenv("KUMA_API_KEY", ""),
        kuma_webhook_secret=os.getenv("KUMA_WEBHOOK_SECRET", ""),
        llm_base_url=os.getenv("LLM_BASE_URL", "").rstrip("/"),
        llm_model=os.getenv("LLM_MODEL", ""),
        llm_api_key=os.getenv("LLM_API_KEY", "not-needed"),
        ntfy_url=os.getenv("NTFY_URL", ""),
        ntfy_token=os.getenv("NTFY_TOKEN", ""),
        data_dir=os.getenv("DATA_DIR", "/data"),
        assistant_name=os.getenv("ASSISTANT_NAME", "DAX"),
        ha_url=os.getenv("HA_URL", "").rstrip("/"),
        ha_token=os.getenv("HA_TOKEN", ""),
        ha_verify_tls=_bool("HA_VERIFY_TLS", True),
        frigate_url=os.getenv("FRIGATE_URL", "").rstrip("/"),
        frigate_verify_tls=_bool("FRIGATE_VERIFY_TLS", True),
        dashboard_url=os.getenv("DASHBOARD_URL", "").rstrip("/"),
        dashboard_verify_tls=_bool("DASHBOARD_VERIFY_TLS", True),
        links_file=os.getenv("LINKS_FILE", "/data/links.json"),
        briefing_time=os.getenv("BRIEFING_TIME", "07:00"),
        backup_dir=os.getenv("BACKUP_DIR", "/backups"),
        backup_keep=int(os.getenv("BACKUP_KEEP", "30")),
        backup_time=os.getenv("BACKUP_TIME", "03:15"),
    )
