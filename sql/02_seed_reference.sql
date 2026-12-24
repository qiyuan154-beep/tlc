\set ON_ERROR_STOP on

INSERT INTO core.platform(platform_code, platform_name, hvfhs_license_num, is_current)
VALUES
  ('UBER','Uber','HV0003',true),
  ('LYFT','Lyft','HV0005',true),
  ('JUNO','Juno','HV0002',false),
  ('VIA','Via','HV0004',false)
ON CONFLICT (platform_code) DO UPDATE
SET platform_name = EXCLUDED.platform_name,
    hvfhs_license_num = EXCLUDED.hvfhs_license_num,
    is_current = EXCLUDED.is_current;

INSERT INTO knowledge.document(document_key,title,body,source_type,metadata)
VALUES
 ('metric.trip_count','订单量','真实聚合口径优先使用 core.hourly_zone_metric.trip_count；样本明细计数仅代表抽样记录，不直接代表全市规模。','metric_definition','{"data_class":"REAL_TLC_DERIVED"}'),
 ('metric.wait_time','等待时间','request_datetime 到 pickup_datetime 的秒数。原始字段缺失时不插补，聚合分母只包含可计算记录。','metric_definition','{"data_class":"REAL_TLC_DERIVED"}'),
 ('metric.cancel_rate','取消率','仅由独立生成的 sim.order_request 合成请求计算，不把 TLC 已完成行程改写为取消订单。','metric_definition','{"data_class":"SYNTHETIC"}'),
 ('map.od_line','OD 区域连线','使用 Taxi Zone 中心点绘制的区域级示意连线，不代表 GPS 轨迹或真实道路路线。','metric_definition','{"data_class":"REAL_TLC_DERIVED"}')
ON CONFLICT (document_key) DO UPDATE SET body=EXCLUDED.body, metadata=EXCLUDED.metadata, updated_at=now();

