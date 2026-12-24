import random
from datetime import datetime, timedelta, timezone

from tlc_pipeline.simulator import DriverIndex, DriverState


def test_index_matches_original_driver_scan_across_updates():
    rng = random.Random(41)
    start = datetime(2024, 1, 1, tzinfo=timezone.utc)
    drivers = [DriverState(i, i % 2, start + timedelta(minutes=i % 13), i % 7)
               for i in range(1, 201)]
    index = DriverIndex(drivers)

    for minute in range(300):
        platform = rng.randrange(2)
        zone = rng.randrange(7)
        pickup_at = start + timedelta(minutes=minute)
        eligible = [driver for driver in drivers
                    if driver.platform_id == platform and
                    driver.available_at + timedelta(minutes=5 if driver.zone_id == zone else 20) <= pickup_at]
        expected = min(eligible, key=lambda driver: driver.available_at) if eligible else None
        actual = index.first_eligible(platform, zone, pickup_at)
        assert actual is expected
        if actual is not None:
            index.update(actual, pickup_at + timedelta(minutes=rng.randrange(2, 50)), rng.randrange(7))


def test_reserve_index_matches_earliest_available_driver():
    start = datetime(2024, 1, 1, tzinfo=timezone.utc)
    drivers = [DriverState(i, 1, start, i % 3) for i in range(10)]
    index = DriverIndex(drivers)
    for minute in range(20):
        at = start + timedelta(minutes=minute)
        eligible = [driver for driver in drivers if driver.available_at <= at]
        expected = min(eligible, key=lambda driver: driver.available_at) if eligible else None
        actual = index.first_available(1, at)
        assert actual is expected
        if actual is not None:
            index.update(actual, at + timedelta(minutes=7), actual.zone_id)
