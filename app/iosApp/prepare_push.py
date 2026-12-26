"""Generate the optional iOS client configuration without copying server credentials."""

import json
import os
import plistlib
from pathlib import Path


def configuration(env):
    defaults = json.loads(env.get("WINGBELL_CLIENT_JSON") or "{}")
    fields = {
        "GOOGLE_APP_ID": "FIREBASE_IOS_APP_ID",
        "API_KEY": "FIREBASE_IOS_API_KEY",
        "PROJECT_ID": "FIREBASE_PROJECT_ID",
        "GCM_SENDER_ID": "FIREBASE_SENDER_ID",
    }
    values = {k: env.get(key) or defaults.get(key, "") for k, key in fields.items()}
    if not values["GOOGLE_APP_ID"] and not values["API_KEY"]:
        return None
    if not all(isinstance(value, str) and value.strip() for value in values.values()):
        raise ValueError("Incomplete iOS Firebase client configuration")
    return dict(values, BUNDLE_ID="life.kancy.wingbell", PLIST_VERSION="1", IS_GCM_ENABLED=True)


if __name__ == "__main__":
    settings = configuration(os.environ)
    if settings:
        dest = Path(__file__).parent / "build" / "GoogleService-Info.plist"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(plistlib.dumps(settings))
    print("firebase.yml" if settings else "project.yml")
