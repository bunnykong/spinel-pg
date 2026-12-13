# Live PostgreSQL command status and tuple-count cases.
# Runs identically through spinel-pg and the pg gem on the same server.

def ct_live_observe(label, result, check_cmd_tag)
  status = result.cmd_status
  tuples = result.cmd_tuples
  if !tuples.is_a?(Integer)
    raise label + ": cmd_tuples is not an Integer"
  end
  if check_cmd_tag && status != result.cmd_tag
    raise label + ": cmd_status != cmd_tag"
  end
  puts label + " | " + status + " | " + tuples.to_s
end

def run_live_cmd_tuples(client, copy_path, check_cmd_tag)
  # --- exec: DDL, DML, SELECT, cursor MOVE/FETCH, COPY, empty, multi-stmt ----

  ct_live_observe("exec:create_table",
                  client.exec("CREATE TABLE ct_items (id int PRIMARY KEY, name text)"),
                  check_cmd_tag)
  ct_live_observe("exec:insert_2",
                  client.exec("INSERT INTO ct_items VALUES (1, 'a'), (2, 'b')"),
                  check_cmd_tag)
  ct_live_observe("exec:insert_0",
                  client.exec("INSERT INTO ct_items SELECT 9, 'z' WHERE false"),
                  check_cmd_tag)
  ct_live_observe("exec:insert_returning",
                  client.exec("INSERT INTO ct_items VALUES (3, 'c') RETURNING id"),
                  check_cmd_tag)
  ct_live_observe("exec:update_2",
                  client.exec("UPDATE ct_items SET name = 'x' WHERE id <= 2"),
                  check_cmd_tag)
  ct_live_observe("exec:update_0",
                  client.exec("UPDATE ct_items SET name = 'y' WHERE id > 99"),
                  check_cmd_tag)
  ct_live_observe("exec:update_returning",
                  client.exec("UPDATE ct_items SET name = 'u' WHERE id = 1 RETURNING id"),
                  check_cmd_tag)
  ct_live_observe("exec:delete_1",
                  client.exec("DELETE FROM ct_items WHERE id = 3"),
                  check_cmd_tag)
  ct_live_observe("exec:delete_0",
                  client.exec("DELETE FROM ct_items WHERE id > 99"),
                  check_cmd_tag)
  ct_live_observe("exec:delete_returning",
                  client.exec("DELETE FROM ct_items WHERE id = 2 RETURNING id"),
                  check_cmd_tag)
  # Upserts in place of the MERGE cases in run_live_merge_cmd_tuples. Later
  # cases count these rows.
  client.exec("INSERT INTO ct_items VALUES (1, 'm1'), (2, 'm2') ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name")
  client.exec("INSERT INTO ct_items VALUES (2, 'm2b'), (3, 'm3') ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name")
  ct_live_observe("exec:select_3",
                  client.exec("SELECT id, name FROM ct_items ORDER BY id"),
                  check_cmd_tag)
  ct_live_observe("exec:select_0",
                  client.exec("SELECT id, name FROM ct_items WHERE false"),
                  check_cmd_tag)
  ct_live_observe("exec:create_table_as",
                  client.exec("CREATE TABLE ct_as AS SELECT id, name FROM ct_items"),
                  check_cmd_tag)
  ct_live_observe("exec:alter_table",
                  client.exec("ALTER TABLE ct_as ADD COLUMN extra int"),
                  check_cmd_tag)
  ct_live_observe("exec:truncate_table",
                  client.exec("TRUNCATE TABLE ct_as"),
                  check_cmd_tag)
  ct_live_observe("exec:drop_table",
                  client.exec("DROP TABLE ct_as"),
                  check_cmd_tag)

  client.exec("INSERT INTO ct_items VALUES (4, 'd')")
  ct_live_observe("exec:begin", client.exec("BEGIN"), check_cmd_tag)
  ct_live_observe("exec:declare",
                  client.exec("DECLARE cur_exec CURSOR FOR SELECT id FROM ct_items ORDER BY id"),
                  check_cmd_tag)
  ct_live_observe("exec:move_1", client.exec("MOVE 1 IN cur_exec"), check_cmd_tag)
  ct_live_observe("exec:fetch_2", client.exec("FETCH 2 FROM cur_exec"), check_cmd_tag)
  ct_live_observe("exec:fetch_partial", client.exec("FETCH 10 FROM cur_exec"), check_cmd_tag)
  ct_live_observe("exec:fetch_eof", client.exec("FETCH 10 FROM cur_exec"), check_cmd_tag)
  ct_live_observe("exec:move_eof", client.exec("MOVE 10 IN cur_exec"), check_cmd_tag)
  ct_live_observe("exec:close_cursor", client.exec("CLOSE cur_exec"), check_cmd_tag)
  ct_live_observe("exec:commit", client.exec("COMMIT"), check_cmd_tag)

  ct_live_observe("exec:copy_to",
                  client.exec("COPY ct_items TO '" + copy_path + "'"),
                  check_cmd_tag)
  client.exec("CREATE TEMP TABLE ct_copy (id int, name text)")
  ct_live_observe("exec:copy_from",
                  client.exec("COPY ct_copy FROM '" + copy_path + "'"),
                  check_cmd_tag)
  ct_live_observe("exec:copy_0",
                  client.exec("COPY (SELECT * FROM ct_items WHERE false) TO '" + copy_path + "'"),
                  check_cmd_tag)

  ct_live_observe("exec:empty", client.exec(""), check_cmd_tag)
  ct_live_observe("exec:whitespace", client.exec("   "), check_cmd_tag)
  ct_live_observe("exec:comment", client.exec("-- empty comment"), check_cmd_tag)
  ct_live_observe("exec:semicolon", client.exec(";"), check_cmd_tag)

  ct_live_observe("multi:insert_update",
                  client.exec("INSERT INTO ct_items VALUES (10, 'p'); " +
                              "UPDATE ct_items SET name = 'q' WHERE id IN (1, 2)"),
                  check_cmd_tag)
  ct_live_observe("multi:update_select",
                  client.exec("UPDATE ct_items SET name = 'r' WHERE id = 1; " +
                              "SELECT id FROM ct_items WHERE id <= 3 ORDER BY id"),
                  check_cmd_tag)
  ct_live_observe("multi:select_delete",
                  client.exec("SELECT id FROM ct_items; DELETE FROM ct_items WHERE id = 10"),
                  check_cmd_tag)
  client.exec("UPDATE ct_items SET name = 'z' WHERE id = 1")
  ct_live_observe("multi:begin_select_commit",
                  client.exec("BEGIN; SELECT id FROM ct_items; COMMIT"),
                  check_cmd_tag)
  ct_live_observe("multi:insert_ddl",
                  client.exec("INSERT INTO ct_items VALUES (11, 'tmp'); CREATE TEMP TABLE ct_multi_ddl (x int)"),
                  check_cmd_tag)
  ct_live_observe("multi:select_trailing_semi",
                  client.exec("SELECT id FROM ct_items WHERE id <= 2; ;"),
                  check_cmd_tag)
  ct_live_observe("multi:begin_insert_rollback",
                  client.exec("BEGIN; INSERT INTO ct_items VALUES (12, 'rb'); ROLLBACK"),
                  check_cmd_tag)
  client.exec("DELETE FROM ct_items WHERE id = 11")

  # --- exec_params: every command category through extended unnamed portal ---

  ct_live_observe("params:insert_2",
                  client.exec_params("INSERT INTO ct_items VALUES ($1::int, $2::text), ($3::int, $4::text)",
                                     ["20", "a", "21", "b"]),
                  check_cmd_tag)
  ct_live_observe("params:insert_0",
                  client.exec_params("INSERT INTO ct_items SELECT $1::int, $2::text WHERE false",
                                     ["99", "z"]),
                  check_cmd_tag)
  ct_live_observe("params:insert_returning",
                  client.exec_params("INSERT INTO ct_items VALUES ($1::int, $2::text) RETURNING id",
                                     ["22", "c"]),
                  check_cmd_tag)
  ct_live_observe("params:update_2",
                  client.exec_params("UPDATE ct_items SET name = $1::text WHERE id >= $2::int AND id <= $3::int",
                                     ["up", "20", "21"]),
                  check_cmd_tag)
  ct_live_observe("params:update_0",
                  client.exec_params("UPDATE ct_items SET name = $1::text WHERE id > $2::int",
                                     ["up", "999"]),
                  check_cmd_tag)
  ct_live_observe("params:delete_3",
                  client.exec_params("DELETE FROM ct_items WHERE id >= $1::int", ["20"]),
                  check_cmd_tag)
  ct_live_observe("params:delete_0",
                  client.exec_params("DELETE FROM ct_items WHERE id >= $1::int", ["999"]),
                  check_cmd_tag)
  client.exec("INSERT INTO ct_items VALUES (1, 'pm1'), (23, 'pm23') ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name")
  ct_live_observe("params:select_3",
                  client.exec_params("SELECT id FROM ct_items WHERE id <= $1::int ORDER BY id", ["3"]),
                  check_cmd_tag)
  ct_live_observe("params:select_0",
                  client.exec_params("SELECT id FROM ct_items WHERE id > $1::int", ["999"]),
                  check_cmd_tag)

  ct_live_observe("params:begin", client.exec_params("BEGIN", []), check_cmd_tag)
  ct_live_observe("params:declare",
                  client.exec_params("DECLARE cur_params CURSOR FOR SELECT id FROM ct_items WHERE id <= $1::int ORDER BY id", ["4"]),
                  check_cmd_tag)
  ct_live_observe("params:move_1", client.exec_params("MOVE 1 IN cur_params", []), check_cmd_tag)
  ct_live_observe("params:fetch_2", client.exec_params("FETCH 2 FROM cur_params", []), check_cmd_tag)
  ct_live_observe("params:fetch_partial", client.exec_params("FETCH 10 FROM cur_params", []), check_cmd_tag)
  ct_live_observe("params:fetch_0", client.exec_params("FETCH 10 FROM cur_params", []), check_cmd_tag)
  ct_live_observe("params:move_0", client.exec_params("MOVE 10 IN cur_params", []), check_cmd_tag)
  ct_live_observe("params:close_cursor", client.exec_params("CLOSE cur_params", []), check_cmd_tag)
  ct_live_observe("params:commit", client.exec_params("COMMIT", []), check_cmd_tag)

  ct_live_observe("params:copy_to",
                  client.exec_params("COPY ct_items TO '" + copy_path + "'", []),
                  check_cmd_tag)
  ct_live_observe("params:copy_from",
                  client.exec_params("COPY ct_copy FROM '" + copy_path + "'", []),
                  check_cmd_tag)
  ct_live_observe("params:copy_0",
                  client.exec_params("COPY (SELECT * FROM ct_items WHERE false) TO '" + copy_path + "'", []),
                  check_cmd_tag)

  ct_live_observe("params:ddl_create",
                  client.exec_params("CREATE TEMP TABLE ct_params_ddl (x int)", []),
                  check_cmd_tag)
  ct_live_observe("params:ddl_alter",
                  client.exec_params("ALTER TABLE ct_params_ddl ADD COLUMN y text", []),
                  check_cmd_tag)
  ct_live_observe("params:ddl_drop",
                  client.exec_params("DROP TABLE ct_params_ddl", []),
                  check_cmd_tag)
  ct_live_observe("params:ddl_ctas",
                  client.exec_params("CREATE TEMP TABLE ct_params_as AS SELECT id FROM ct_items WHERE id <= 3", []),
                  check_cmd_tag)
  ct_live_observe("params:empty", client.exec_params("", []), check_cmd_tag)
  ct_live_observe("params:whitespace", client.exec_params("   ", []), check_cmd_tag)
  ct_live_observe("params:comment", client.exec_params("-- comment", []), check_cmd_tag)

  client.exec("DELETE FROM ct_items WHERE id = 23")

  # --- prepare + exec_prepared: every command category through named stmts ---

  ct_live_observe("prep:prepare",
                  client.prepare("ct_ins", "INSERT INTO ct_items VALUES ($1::int, $2::text)"),
                  check_cmd_tag)
  ct_live_observe("prep:insert_1", client.exec_prepared("ct_ins", ["30", "pa"]), check_cmd_tag)
  client.prepare("ct_ins0", "INSERT INTO ct_items SELECT $1::int, $2::text WHERE false")
  ct_live_observe("prep:insert_0", client.exec_prepared("ct_ins0", ["31", "pb"]), check_cmd_tag)
  client.prepare("ct_ins_ret", "INSERT INTO ct_items VALUES ($1::int, $2::text) RETURNING id")
  ct_live_observe("prep:insert_returning", client.exec_prepared("ct_ins_ret", ["31", "pb"]), check_cmd_tag)

  client.prepare("ct_upd", "UPDATE ct_items SET name = $1::text WHERE id >= $2::int")
  ct_live_observe("prep:update_2", client.exec_prepared("ct_upd", ["pu", "30"]), check_cmd_tag)
  ct_live_observe("prep:update_0", client.exec_prepared("ct_upd", ["pu", "999"]), check_cmd_tag)

  client.prepare("ct_del", "DELETE FROM ct_items WHERE id >= $1::int")
  ct_live_observe("prep:delete_2", client.exec_prepared("ct_del", ["30"]), check_cmd_tag)
  ct_live_observe("prep:delete_0", client.exec_prepared("ct_del", ["999"]), check_cmd_tag)

  client.exec("INSERT INTO ct_items VALUES (32, 'pm') ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name")

  client.prepare("ct_sel", "SELECT id FROM ct_items WHERE id <= $1::int ORDER BY id")
  ct_live_observe("prep:select_3", client.exec_prepared("ct_sel", ["3"]), check_cmd_tag)
  ct_live_observe("prep:select_0", client.exec_prepared("ct_sel", ["0"]), check_cmd_tag)

  client.prepare("ct_beg", "BEGIN")
  ct_live_observe("prep:begin", client.exec_prepared("ct_beg", []), check_cmd_tag)
  client.prepare("ct_dec", "DECLARE cur_prep CURSOR FOR SELECT id FROM ct_items WHERE id <= $1::int ORDER BY id")
  ct_live_observe("prep:declare", client.exec_prepared("ct_dec", ["4"]), check_cmd_tag)
  client.prepare("ct_mov", "MOVE 1 IN cur_prep")
  ct_live_observe("prep:move_1", client.exec_prepared("ct_mov", []), check_cmd_tag)
  client.prepare("ct_fet", "FETCH 2 FROM cur_prep")
  ct_live_observe("prep:fetch_2", client.exec_prepared("ct_fet", []), check_cmd_tag)
  client.prepare("ct_fet_rest", "FETCH 10 FROM cur_prep")
  ct_live_observe("prep:fetch_partial", client.exec_prepared("ct_fet_rest", []), check_cmd_tag)
  ct_live_observe("prep:fetch_0", client.exec_prepared("ct_fet_rest", []), check_cmd_tag)
  ct_live_observe("prep:move_0", client.exec_prepared("ct_mov", []), check_cmd_tag)
  client.prepare("ct_cls", "CLOSE cur_prep")
  ct_live_observe("prep:close_cursor", client.exec_prepared("ct_cls", []), check_cmd_tag)
  client.prepare("ct_cmt", "COMMIT")
  ct_live_observe("prep:commit", client.exec_prepared("ct_cmt", []), check_cmd_tag)

  client.prepare("ct_cto", "COPY ct_items TO '" + copy_path + "'")
  ct_live_observe("prep:copy_to", client.exec_prepared("ct_cto", []), check_cmd_tag)
  client.prepare("ct_cfr", "COPY ct_copy FROM '" + copy_path + "'")
  ct_live_observe("prep:copy_from", client.exec_prepared("ct_cfr", []), check_cmd_tag)
  client.prepare("ct_c0", "COPY (SELECT * FROM ct_items WHERE false) TO '" + copy_path + "'")
  ct_live_observe("prep:copy_0", client.exec_prepared("ct_c0", []), check_cmd_tag)

  client.prepare("ct_ddl_c", "CREATE TEMP TABLE ct_prep_ddl (x int)")
  ct_live_observe("prep:ddl_create", client.exec_prepared("ct_ddl_c", []), check_cmd_tag)
  client.prepare("ct_ddl_a", "ALTER TABLE ct_prep_ddl ADD COLUMN y text")
  ct_live_observe("prep:ddl_alter", client.exec_prepared("ct_ddl_a", []), check_cmd_tag)
  client.prepare("ct_ddl_d", "DROP TABLE ct_prep_ddl")
  ct_live_observe("prep:ddl_drop", client.exec_prepared("ct_ddl_d", []), check_cmd_tag)
  client.prepare("ct_ddl_as", "CREATE TEMP TABLE ct_prep_as AS SELECT id FROM ct_items WHERE id <= 3")
  ct_live_observe("prep:ddl_ctas", client.exec_prepared("ct_ddl_as", []), check_cmd_tag)

  client.prepare("ct_emp", "")
  ct_live_observe("prep:empty", client.exec_prepared("ct_emp", []), check_cmd_tag)
  ct_live_observe("prep:deallocate", client.exec("DEALLOCATE ct_emp"), check_cmd_tag)
end

def run_live_merge_cmd_tuples(client, check_cmd_tag)
  client.exec("CREATE TABLE ct_merge (id int PRIMARY KEY, name text)")
  client.exec("INSERT INTO ct_merge VALUES (1, 'a')")

  ct_live_observe("exec:merge_2",
                  client.exec("MERGE INTO ct_merge USING (VALUES (1, 'm1'), (2, 'm2')) AS s(id, name) " +
                              "ON ct_merge.id = s.id " +
                              "WHEN MATCHED THEN UPDATE SET name = s.name " +
                              "WHEN NOT MATCHED THEN INSERT (id, name) VALUES (s.id, s.name)"),
                  check_cmd_tag)
  ct_live_observe("exec:merge_0",
                  client.exec("MERGE INTO ct_merge USING (SELECT 1 AS id WHERE false) AS s " +
                              "ON ct_merge.id = s.id WHEN MATCHED THEN DELETE"),
                  check_cmd_tag)
  ct_live_observe("multi:select_merge",
                  client.exec("SELECT id FROM ct_merge WHERE id = 1; " +
                              "MERGE INTO ct_merge USING (VALUES (1, 'z')) AS s(id, name) " +
                              "ON ct_merge.id = s.id WHEN MATCHED THEN UPDATE SET name = s.name"),
                  check_cmd_tag)
  ct_live_observe("params:merge_2",
                  client.exec_params("MERGE INTO ct_merge USING (VALUES ($1::int, $2::text), ($3::int, $4::text)) AS s(id, name) " +
                                     "ON ct_merge.id = s.id " +
                                     "WHEN MATCHED THEN UPDATE SET name = s.name " +
                                     "WHEN NOT MATCHED THEN INSERT (id, name) VALUES (s.id, s.name)",
                                     ["1", "pm1", "23", "pm23"]),
                  check_cmd_tag)
  ct_live_observe("params:merge_0",
                  client.exec_params("MERGE INTO ct_merge USING (SELECT $1::int AS id WHERE false) AS s " +
                                     "ON ct_merge.id = s.id WHEN MATCHED THEN DELETE",
                                     ["1"]),
                  check_cmd_tag)
  client.prepare("ct_mrg",
                 "MERGE INTO ct_merge USING (VALUES ($1::int, $2::text)) AS s(id, name) " +
                 "ON ct_merge.id = s.id " +
                 "WHEN MATCHED THEN UPDATE SET name = s.name " +
                 "WHEN NOT MATCHED THEN INSERT (id, name) VALUES (s.id, s.name)")
  ct_live_observe("prep:merge_1", client.exec_prepared("ct_mrg", ["32", "pm"]), check_cmd_tag)
  client.prepare("ct_mrg0",
                 "MERGE INTO ct_merge USING (SELECT $1::int AS id WHERE false) AS s " +
                 "ON ct_merge.id = s.id WHEN MATCHED THEN DELETE")
  ct_live_observe("prep:merge_0", client.exec_prepared("ct_mrg0", ["32"]), check_cmd_tag)
end

def run_live_returning_cmd_tuples(client, check_cmd_tag)
  client.exec("CREATE TABLE ct_merge_returning (id int PRIMARY KEY, name text)")
  client.exec("INSERT INTO ct_merge_returning VALUES (2, 'm2')")

  ct_live_observe("exec:merge_returning",
                  client.exec("MERGE INTO ct_merge_returning USING (VALUES (2, 'm2b'), (3, 'm3')) AS s(id, name) " +
                              "ON ct_merge_returning.id = s.id " +
                              "WHEN MATCHED THEN UPDATE SET name = s.name " +
                              "WHEN NOT MATCHED THEN INSERT (id, name) VALUES (s.id, s.name) " +
                              "RETURNING ct_merge_returning.id"),
                  check_cmd_tag)
end
