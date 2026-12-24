from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

from dotenv import load_dotenv


@dataclass(frozen=True)
class Settings:
    root: Path
    data_dir: Path
    database_url: str | None

    @classmethod
    def load(cls, root: Path | None = None) -> "Settings":
        project_root = (root or Path.cwd()).resolve()
        load_dotenv(project_root / ".env")
        data_dir = Path(os.getenv("TLC_DATA_DIR", str(project_root / "data")))
        if not data_dir.is_absolute():
            data_dir = project_root / data_dir
        return cls(project_root, data_dir.resolve(), os.getenv("DATABASE_URL"))

    @property
    def raw_dir(self) -> Path:
        return self.data_dir / "raw"

    @property
    def derived_dir(self) -> Path:
        return self.data_dir / "derived"

    @property
    def geo_dir(self) -> Path:
        return self.data_dir / "geo"


PLATFORM_BY_LICENSE = {
    "HV0002": "JUNO",
    "HV0003": "UBER",
    "HV0004": "VIA",
    "HV0005": "LYFT",
}

