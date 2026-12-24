from __future__ import annotations

import csv
import io
import json
import zipfile
from pathlib import Path

import httpx
import shapefile
from pyproj import Transformer


LOOKUP_URL = "https://d37ci6vzurychx.cloudfront.net/misc/taxi_zone_lookup.csv"
SHAPE_URL = "https://d37ci6vzurychx.cloudfront.net/misc/taxi_zones.zip"


def prepare_zones(geo_dir: Path) -> tuple[Path, Path]:
    geo_dir.mkdir(parents=True, exist_ok=True)
    lookup_path = geo_dir / "taxi_zone_lookup.csv"
    zip_path = geo_dir / "taxi_zones.zip"
    with httpx.Client(follow_redirects=True, timeout=120) as client:
        if not lookup_path.exists():
            lookup_path.write_bytes(client.get(LOOKUP_URL).raise_for_status().content)
        if not zip_path.exists():
            zip_path.write_bytes(client.get(SHAPE_URL).raise_for_status().content)
    extract_dir = geo_dir / "taxi_zones"
    extract_dir.mkdir(exist_ok=True)
    with zipfile.ZipFile(zip_path) as archive:
        archive.extractall(extract_dir)
    shp = next(extract_dir.rglob("*.shp"))
    reader = shapefile.Reader(str(shp))
    field_names = [field[0] for field in reader.fields[1:]]
    transformer = Transformer.from_crs("EPSG:2263", "EPSG:4326", always_xy=True)
    features, centroids = [], {}
    for shape_record in reader.iterShapeRecords():
        props = dict(zip(field_names, shape_record.record))
        location_id = int(props.get("LocationID") or props.get("locationid"))
        geometry = shape_record.shape.__geo_interface__
        def project_ring(ring):
            return [list(transformer.transform(x, y)) for x, y in ring]
        if geometry["type"] == "Polygon":
            coordinates = [project_ring(r) for r in geometry["coordinates"]]
        else:
            coordinates = [[project_ring(r) for r in polygon] for polygon in geometry["coordinates"]]
        projected = {"type": geometry["type"], "coordinates": coordinates}
        xmin, ymin, xmax, ymax = shape_record.shape.bbox
        lon, lat = transformer.transform((xmin+xmax)/2, (ymin+ymax)/2)
        centroids[location_id] = (lon, lat)
        features.append({"type":"Feature", "id":location_id, "properties":{"zone_id":location_id,"name":str(location_id)}, "geometry":projected})
    geojson_path = geo_dir / "taxi_zones.geojson"
    geojson_path.write_text(json.dumps({"type":"FeatureCollection","features":features}), encoding="utf-8")
    rows = list(csv.DictReader(io.StringIO(lookup_path.read_text(encoding="utf-8-sig"))))
    enriched = geo_dir / "taxi_zones_enriched.csv"
    with enriched.open("w", newline="", encoding="utf-8") as target:
        writer = csv.writer(target)
        writer.writerow(["zone_id","borough","zone_name","service_zone","centroid_lon","centroid_lat"])
        for row in rows:
            zone_id = int(row["LocationID"])
            lon, lat = centroids.get(zone_id, (None, None))
            writer.writerow([zone_id,row["Borough"],row["Zone"],row["service_zone"],lon,lat])
    return geojson_path, enriched

