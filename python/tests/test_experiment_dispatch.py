from datetime import datetime, timedelta
import random

from tlc_pipeline.experiment import State, dispatch


def reference_dispatch(trips, driver_count, cross_zone_minutes):
    states = {}
    for trip in trips:
        states.setdefault(trip["platform_id"], [])
    per_platform = max(1, driver_count // max(1, len(states)))
    start = trips[0]["pickup_at"] - timedelta(minutes=15)
    for platform_id in states:
        states[platform_id] = [State(start, trips[0]["pickup_zone_id"]) for _ in range(per_platform)]
    completed = 0
    empty_minutes = 0.0
    waits = []
    for trip in trips:
        candidates = []
        for state in states[trip["platform_id"]]:
            reposition = 5 if state.zone == trip["pickup_zone_id"] else cross_zone_minutes
            if state.free_at + timedelta(minutes=reposition) <= trip["pickup_at"]:
                candidates.append((reposition, state))
        if not candidates:
            continue
        reposition, state = min(candidates, key=lambda item: (item[0], item[1].free_at))
        completed += 1
        empty_minutes += reposition
        waits.append(reposition)
        state.free_at = trip["dropoff_at"]
        state.zone = trip["dropoff_zone_id"]
    return {
        "completion_rate": completed / len(trips) if trips else 0,
        "avg_pickup_minutes": sum(waits) / len(waits) if waits else 0,
        "empty_minutes": empty_minutes,
    }


def test_dispatch_matches_scan_without_relaxing_same_zone_pickup():
    start = datetime(2024, 6, 1)
    trips = [
        {"platform_id": 1, "pickup_at": start, "dropoff_at": start + timedelta(minutes=30), "pickup_zone_id": 1, "dropoff_zone_id": 1},
        {"platform_id": 1, "pickup_at": start + timedelta(minutes=10), "dropoff_at": start + timedelta(minutes=20), "pickup_zone_id": 1, "dropoff_zone_id": 2},
        {"platform_id": 1, "pickup_at": start + timedelta(minutes=22), "dropoff_at": start + timedelta(minutes=25), "pickup_zone_id": 1, "dropoff_zone_id": 1},
        {"platform_id": 1, "pickup_at": start + timedelta(minutes=26), "dropoff_at": start + timedelta(minutes=28), "pickup_zone_id": 1, "dropoff_zone_id": 1},
    ]
    assert dispatch(trips, 1, 20) == reference_dispatch(trips, 1, 20)


def test_dispatch_matches_scan_on_random_scenarios():
    rng = random.Random(20251103)
    for _ in range(100):
        pickup = datetime(2024, 6, 1)
        trips = []
        for _ in range(rng.randint(20, 100)):
            pickup += timedelta(minutes=rng.randint(0, 20))
            trips.append({
                "platform_id": rng.randint(1, 3),
                "pickup_at": pickup,
                "dropoff_at": pickup + timedelta(minutes=rng.randint(1, 90)),
                "pickup_zone_id": rng.randint(1, 8),
                "dropoff_zone_id": rng.randint(1, 8),
            })
        for driver_count in (1, 3, 12, 30):
            for cross_zone_minutes in (12, 20):
                actual = dispatch(trips, driver_count, cross_zone_minutes)
                expected = reference_dispatch(trips, driver_count, cross_zone_minutes)
                assert actual == expected
