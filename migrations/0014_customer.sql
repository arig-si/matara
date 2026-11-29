-- The requester of a Work Item is now called its customer (customer / supplier): a Station for a child, a User
-- for a Work Order. Names only; no row changes. History Events are append-only, so the details of events written
-- before this keep the key 'requester_id'.

ALTER TABLE work_items RENAME COLUMN requesting_station_id TO customer_station_id;
ALTER TABLE work_items RENAME COLUMN requester_user_id TO customer_user_id;

ALTER TABLE work_items RENAME CONSTRAINT work_items_requesting_station_id_fkey TO work_items_customer_station_id_fkey;
ALTER TABLE work_items RENAME CONSTRAINT work_items_requester_user_id_fkey TO work_items_customer_user_id_fkey;

ALTER INDEX work_items_requester RENAME TO work_items_customer;
