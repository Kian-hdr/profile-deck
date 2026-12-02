#!/usr/bin/env python3
"""Record the credit balance and month spend read from OpenAI Platform Home."""
import argparse
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
import fcntl
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import tempfile


def usd(text):
    try:
        value = Decimal(text)
    except InvalidOperation as error:
        raise argparse.ArgumentTypeError("Enter a USD amount without the currency symbol.") from error
    if not value.is_finite() or abs(value) > Decimal("1e12"):
        raise argparse.ArgumentTypeError("Enter a finite USD amount.")
    return float(value)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, help="Exact Prompt Balance account name")
    parser.add_argument("--organization", required=True, help="Organization displayed on Platform Home")
    parser.add_argument("--checked-at", required=True, help="Timestamp of the dashboard check in ISO 8601")
    parser.add_argument("--credit-usd", required=True, type=usd)
    parser.add_argument("--month-spend-usd", required=True, type=usd)
    options = parser.parse_args()
    if not options.organization or options.source.casefold() not in {
        options.organization.casefold(), (options.organization + " API").casefold()
    }:
        parser.error("The dashboard organization must match the billing source name.")
    try:
        checked = datetime.fromisoformat(options.checked_at.replace("Z", "+00:00"))
        if checked.tzinfo is None or checked.timestamp() < 0 or checked > datetime.now(timezone.utc):
            raise ValueError
    except ValueError:
        parser.error("Use a past, timezone-qualified dashboard check time.")

    support = Path.home() / "Library/Application Support"
    database = support / "Prompt Balance/usage.sqlite"
    with sqlite3.connect(database.as_uri() + "?mode=ro", uri=True) as connection:
        accounts = connection.execute(
            "SELECT id, accountName FROM provider_accounts WHERE provider=? AND accountName=? COLLATE NOCASE LIMIT 2",
            ("openAIAPI", options.source),
        ).fetchall()
    if len(accounts) != 1:
        parser.error("The billing source name must identify exactly one OpenAI account.")
    source_id, source_name = accounts[0]
    directory = support / "Profile Deck/Billing Observations"
    directory.mkdir(mode=0o700, exist_ok=True)
    file = directory / (hashlib.sha256(source_id.encode()).hexdigest() + ".json")
    reading = {
        "sourceID": source_id,
        "sourceName": source_name,
        "organization": options.organization,
        "observedUnixSeconds": checked.timestamp(),
        "creditUSD": options.credit_usd,
        "monthSpendUSD": options.month_spend_usd,
    }
    lock_fd = os.open(directory / ".write-lock", os.O_CREAT | os.O_RDWR, 0o600)
    with os.fdopen(lock_fd, "r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if file.exists():
            previous = json.loads(file.read_text())
            if checked.timestamp() <= previous["observedUnixSeconds"]:
                parser.error("A newer or same-time dashboard check is already saved.")

        with tempfile.NamedTemporaryFile(mode="w", dir=directory, delete=False) as staging:
            try:
                json.dump(reading, staging)
                staging.close()
                os.replace(staging.name, file)
            finally:
                Path(staging.name).unlink(missing_ok=True)
    print(f"Recorded the {options.organization} dashboard reading from {checked.isoformat()}.")


if __name__ == "__main__":
    main()
