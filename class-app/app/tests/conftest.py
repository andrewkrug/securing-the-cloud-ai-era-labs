import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
os.environ.setdefault("DATA_DIR", str(HERE.parent.parent / "data"))
os.environ.setdefault("TARGET_RELEASE", "2023.12.20261211")
