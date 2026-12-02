-- Задание 1. Стенд и начальные инварианты
SELECT * FROM l15_v_reconciliation;
SELECT status, COUNT(*) FROM l15_orders GROUP BY status ORDER BY status;
SELECT COUNT(*) FROM l15_outbox_events;
SELECT COUNT(*) FROM l15_processed_events;
SELECT COUNT(*) FROM l15_dead_letters;
SELECT (SELECT COUNT(*) FROM l15_orders) AS orders, (SELECT COUNT(*) FROM l15_outbox_events) AS outbox;
-- повторная вставка заказов из seed
INSERT INTO l15_orders(order_id,customer_id,order_date,channel,status,amount)
SELECT 1530000+i, 1510000 + ((i-1)%240)+1, DATE '2025-01-01'+ (i%180),
       CASE i%3 WHEN 0 THEN 'web' WHEN 1 THEN 'app' ELSE 'partner' END,
       CASE WHEN i%5=0 THEN 'cancelled' WHEN i%7=0 THEN 'pending' ELSE 'paid' END,
       (120+(i*37)%700)::numeric(12,2)
FROM generate_series(1,1800) i
ON CONFLICT(order_id) DO NOTHING;
SELECT (SELECT COUNT(*) FROM l15_orders) AS orders, (SELECT COUNT(*) FROM l15_outbox_events) AS outbox;

-- Задание 2. Атомарность источника
SELECT order_id, status, version FROM l15_orders WHERE order_id = 1530005;
SELECT event_key, version FROM l15_outbox_events WHERE order_id = 1530005 ORDER BY version;
BEGIN;
UPDATE l15_orders SET status = 'paid' WHERE order_id = 1530005;
SELECT order_id, status, version FROM l15_orders WHERE order_id = 1530005;
SELECT event_key FROM l15_outbox_events WHERE order_id = 1530005;
ROLLBACK;
SELECT order_id, status, version FROM l15_orders WHERE order_id = 1530005;
SELECT event_key FROM l15_outbox_events WHERE order_id = 1530005;
SELECT COUNT(*) AS events_total FROM l15_outbox_events;

-- Задание 3. Три изменения и микропартии
SELECT * FROM l15_v_reconciliation;
UPDATE l15_orders SET status = 'paid' WHERE order_id = 1530005;
UPDATE l15_orders SET amount = 999.00 WHERE order_id = 1530011;
UPDATE l15_orders SET channel = 'partner' WHERE order_id = 1530012;
UPDATE l15_orders SET status = 'paid' WHERE order_id = 1530005;
SELECT order_id, status, version FROM l15_orders WHERE order_id = 1530005;
SELECT COUNT(*) AS pending_events FROM l15_outbox_events o
WHERE NOT EXISTS (SELECT 1 FROM l15_processed_events p WHERE p.event_key = o.event_key);
SELECT event_id, event_key FROM l15_outbox_events ORDER BY event_id DESC LIMIT 3;
SELECT * FROM l15_v_reconciliation;
SELECT l15_apply_batch(2) AS first_batch;
SELECT * FROM l15_v_reconciliation;
SELECT l15_apply_batch(100) AS catch_up;
SELECT * FROM l15_v_reconciliation;

-- Задание 4. Повторная доставка
SELECT l15_apply_batch(100);
SELECT * FROM l15_v_reconciliation;
SELECT COUNT(*) AS outbox_rows, COUNT(DISTINCT event_key) AS outbox_keys FROM l15_outbox_events;
SELECT COUNT(*) AS processed_rows, COUNT(DISTINCT event_key) AS processed_keys FROM l15_processed_events;

-- Задание 5. Поздняя доставка
SELECT revenue FROM l15_daily_metrics WHERE order_date = DATE '2025-01-15' AND channel = 'app';
INSERT INTO l15_orders(order_id,customer_id,order_date,channel,status,amount)
VALUES (1539901,1510001,DATE '2025-01-15','app','paid',450.00)
ON CONFLICT(order_id) DO NOTHING;
INSERT INTO l15_orders(order_id,customer_id,order_date,channel,status,amount)
VALUES (1539901,1510001,DATE '2025-01-15','app','paid',450.00)
ON CONFLICT(order_id) DO NOTHING;
SELECT event_key, created_at, payload->>'order_date' FROM l15_outbox_events WHERE order_id = 1539901;
SELECT l15_apply_batch(100);
SELECT revenue FROM l15_daily_metrics WHERE order_date = DATE '2025-01-15' AND channel = 'app';
SELECT * FROM l15_v_reconciliation;

-- Задание 6. Poison message (блок E)
INSERT INTO l15_outbox_events(event_key,order_id,version,event_kind,payload)
VALUES('demo:bad:1539998:v1',1539998,1,'TEST_BAD',
'{"order_id":1539998,"version":1,"customer_id":1510001,
"order_date":"2025-01-10","channel":"web","status":"paid",
"amount":"not-a-number"}'::jsonb)
ON CONFLICT(event_key) DO NOTHING;
SELECT l15_apply_batch(100);
SELECT event_key, reason FROM l15_dead_letters;
SELECT event_key, outcome FROM l15_processed_events WHERE event_key = 'demo:bad:1539998:v1';
SELECT * FROM l15_v_reconciliation;

-- Задание 7. Устаревшая версия (блок H)
INSERT INTO l15_outbox_events(event_key,order_id,version,event_kind,payload)
VALUES('demo:replay:1530011:v1',1530011,1,'REPLAY',
'{"order_id":1530011,"version":1,"customer_id":1510011,
"order_date":"2025-01-12","channel":"partner","status":"paid",
"amount":130.00}'::jsonb)
ON CONFLICT(event_key) DO NOTHING;
SELECT l15_apply_batch(100);
SELECT order_id, amount, last_version FROM l15_order_projection WHERE order_id = 1530011;
SELECT event_key, outcome FROM l15_processed_events WHERE event_key IN ('demo:replay:1530011:v1','demo:bad:1539998:v1');
SELECT * FROM l15_v_reconciliation;

-- Задание 8. Дельты: paid -> cancelled, сумма +25, web -> app
DROP TABLE IF EXISTS l15_metrics_before;
CREATE TABLE l15_metrics_before AS SELECT * FROM l15_daily_metrics;
SELECT order_id, order_date, channel, status, amount FROM l15_orders WHERE order_id IN (1530001, 1530002, 1530003) ORDER BY order_id;
UPDATE l15_orders SET status = 'cancelled' WHERE order_id = 1530001;
UPDATE l15_orders SET amount = amount + 25 WHERE order_id = 1530002;
UPDATE l15_orders SET channel = 'app' WHERE order_id = 1530003;
SELECT l15_apply_batch(100);
SELECT COALESCE(a.order_date, b.order_date) AS order_date, COALESCE(a.channel, b.channel) AS channel,
       COALESCE(b.paid_orders, 0) AS orders_before, COALESCE(a.paid_orders, 0) AS orders_after,
       COALESCE(b.revenue, 0) AS revenue_before, COALESCE(a.revenue, 0) AS revenue_after,
       COALESCE(a.revenue, 0) - COALESCE(b.revenue, 0) AS delta
FROM l15_daily_metrics a FULL JOIN l15_metrics_before b ON a.order_date = b.order_date AND a.channel = b.channel
WHERE a.revenue IS DISTINCT FROM b.revenue OR a.paid_orders IS DISTINCT FROM b.paid_orders
ORDER BY 1, 2;

-- Итоговая сверка
SELECT * FROM l15_v_reconciliation;
SELECT COALESCE(p.order_date, m.order_date) AS order_date, COALESCE(p.channel, m.channel) AS channel,
       p.cnt, p.revenue AS projection_revenue, m.paid_orders, m.revenue AS mart_revenue
FROM (SELECT order_date, channel, COUNT(*) AS cnt, SUM(amount) AS revenue
      FROM l15_order_projection WHERE status = 'paid' GROUP BY 1, 2) p
FULL JOIN l15_daily_metrics m ON m.order_date = p.order_date AND m.channel = p.channel
WHERE (p.cnt IS DISTINCT FROM m.paid_orders OR p.revenue IS DISTINCT FROM m.revenue)
  AND NOT (p.cnt IS NULL AND m.paid_orders = 0 AND m.revenue = 0);
SELECT outcome, COUNT(*) FROM l15_processed_events GROUP BY outcome ORDER BY 1;
