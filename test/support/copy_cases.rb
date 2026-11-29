# Live PostgreSQL COPY refusal cases, runnable under Spinel and CRuby.

LIVE_COPY_OUT_MSG = "pg: COPY TO STDOUT is not supported: the statement ran on the server and its output was discarded"

def live_copy_check(name, passed)
  raise "failed: " + name unless passed
  puts name + " true"
end

def live_copy_refused(expected_msg)
  caught = false
  begin
    yield
  rescue RuntimeError
    return false
  rescue PG::FeatureNotSupported => error
    caught = error.class.to_s == "PG::FeatureNotSupported" &&
             error.is_a?(PG::Error) &&
             error.message == expected_msg &&
             error.result.error_field(PG::PG_DIAG_SQLSTATE).nil?
  end
  caught
end

def live_copy_server_error(expected_class, expected_state)
  caught = false
  begin
    yield
  rescue RuntimeError
    return false
  rescue PG::Error => error
    caught = error.class.to_s == expected_class &&
             error.is_a?(PG::ServerError) &&
             error.result.error_field(PG::PG_DIAG_SQLSTATE) == expected_state
  end
  caught
end

def live_copy_three_followups(client, expected_status)
  r1 = client.exec("SELECT 101")
  s1 = client.transaction_status
  r2 = client.exec("SELECT 202")
  s2 = client.transaction_status
  r3 = client.exec("SELECT 303")
  s3 = client.transaction_status
  r1.ntuples == 1 && r1.getvalue(0, 0) == "101" && s1 == expected_status &&
    r2.ntuples == 1 && r2.getvalue(0, 0) == "202" && s2 == expected_status &&
    r3.ntuples == 1 && r3.getvalue(0, 0) == "303" && s3 == expected_status
end

def run_live_copy(client)
  client.exec("CREATE TEMP TABLE copy_items (id integer, label text)")
  client.exec("INSERT INTO copy_items VALUES (1, 'alpha'), (2, 'beta')")
  # Generous timeout so loaded runners don't trip it; a real timeout would raise
  # PG::QueryCanceled rather than PG::FeatureNotSupported anyway.
  client.exec("SET statement_timeout = 5000")

  # Simple query: COPY TO STDOUT and COPY FROM STDIN both refuse and stay usable.
  ok = live_copy_refused(LIVE_COPY_OUT_MSG) { client.exec("COPY copy_items TO STDOUT") }
  live_copy_check("exec_copy_out", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                   live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec("COPY copy_items FROM STDIN") }
  live_copy_check("exec_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                  live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # COPY (INSERT ... RETURNING ...) TO STDOUT runs on the server before draining;
  # outside a transaction the insert commits even though the client raises.
  client.exec("CREATE TEMP TABLE copy_cte (id integer)")
  ok = live_copy_refused(LIVE_COPY_OUT_MSG) do
    client.exec("COPY (INSERT INTO copy_cte VALUES (99) RETURNING id) TO STDOUT")
  end
  live_copy_check("copy_out_cte_commits", ok && client.ready? &&
                                          client.transaction_status == PG::PQTRANS_IDLE &&
                                          client.exec("SELECT count(*) FROM copy_cte WHERE id = 99").getvalue(0, 0) == "1" &&
                                          live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Extended query: exec_params for both directions.
  ok = live_copy_refused(LIVE_COPY_OUT_MSG) { client.exec_params("COPY copy_items TO STDOUT", []) }
  live_copy_check("params_copy_out", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                     live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec_params("COPY copy_items FROM STDIN", []) }
  live_copy_check("params_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                    live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Extended query: prepared statements for both directions.
  client.prepare("live_copy_out", "COPY copy_items TO STDOUT")
  ok = live_copy_refused(LIVE_COPY_OUT_MSG) { client.exec_prepared("live_copy_out", []) }
  live_copy_check("prepared_copy_out", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                       live_copy_three_followups(client, PG::PQTRANS_IDLE))

  client.prepare("live_copy_in", "COPY copy_items FROM STDIN")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec_prepared("live_copy_in", []) }
  live_copy_check("prepared_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                      live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # COPY FROM STDIN WITH (FREEZE) on a table not created/truncated in the current
  # subtransaction: PostgreSQL sends 'G' then raises 55000 before reading the
  # pipelined Sync. Surface the real server error and stay synchronized.
  ok = live_copy_server_error("PG::ObjectNotInPrerequisiteState", "55000") do
    client.exec("COPY copy_items FROM STDIN WITH (FREEZE)")
  end
  live_copy_check("freeze_exec_55000", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                       live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_server_error("PG::ObjectNotInPrerequisiteState", "55000") do
    client.exec_params("COPY copy_items FROM STDIN WITH (FREEZE)", [])
  end
  live_copy_check("freeze_params_55000", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                         live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Two consecutive extended COPY FREEZE calls must both raise 55000 (no stale Z).
  ok1 = live_copy_server_error("PG::ObjectNotInPrerequisiteState", "55000") do
    client.exec_params("COPY copy_items FROM STDIN WITH (FREEZE)", [])
  end
  ok2 = live_copy_server_error("PG::ObjectNotInPrerequisiteState", "55000") do
    client.exec_params("COPY copy_items FROM STDIN WITH (FREEZE)", [])
  end
  live_copy_check("freeze_params_twice", ok1 && ok2 && client.transaction_status == PG::PQTRANS_IDLE &&
                                         live_copy_three_followups(client, PG::PQTRANS_IDLE))

  client.exec("BEGIN")
  ok = live_copy_server_error("PG::ObjectNotInPrerequisiteState", "55000") do
    client.exec_params("COPY copy_items FROM STDIN WITH (FREEZE)", [])
  end
  st_after = client.transaction_status
  rb = client.exec("ROLLBACK")
  live_copy_check("tx_freeze_params_55000", ok && st_after == PG::PQTRANS_INERROR &&
                                            rb.cmd_tag == "ROLLBACK" &&
                                            client.transaction_status == PG::PQTRANS_IDLE &&
                                            live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Failing BEFORE INSERT FOR EACH STATEMENT trigger: PostgreSQL sends
  # CopyInResponse ('G') and raises P0001 before reading the pipelined Sync.
  # Surface the real trigger error and keep consecutive follow-ups aligned.
  client.exec("CREATE TEMP TABLE copy_trig (v text)")
  client.exec("CREATE FUNCTION pg_temp.copy_fail_stmt() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'before statement boom' USING ERRCODE = 'P0001'; END; $$")
  client.exec("CREATE TRIGGER tr_copy_fail BEFORE INSERT ON copy_trig FOR EACH STATEMENT EXECUTE FUNCTION pg_temp.copy_fail_stmt()")

  ok = live_copy_server_error("PG::ServerError", "P0001") { client.exec("COPY copy_trig FROM STDIN") }
  live_copy_check("trigger_exec_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                          live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_server_error("PG::ServerError", "P0001") { client.exec_params("COPY copy_trig FROM STDIN", []) }
  live_copy_check("trigger_params_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                            live_copy_three_followups(client, PG::PQTRANS_IDLE))

  client.prepare("live_copy_trig", "COPY copy_trig FROM STDIN")
  ok = live_copy_server_error("PG::ServerError", "P0001") { client.exec_prepared("live_copy_trig", []) }
  live_copy_check("trigger_prepared_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                              live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Binary COPY reads the header before firing BEFORE INSERT statement triggers,
  # so CopyFail aborts it before the trigger runs (PG::FeatureNotSupported).
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") do
    client.exec_params("COPY copy_trig FROM STDIN WITH (FORMAT binary)", [])
  end
  live_copy_check("trigger_binary_params_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                                   live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Trigger spoofing the exact CopyFail SQLSTATE (57014) and message: lacks our
  # per-operation marker and has routine exec_stmt_raise, so PG::QueryCanceled is preserved.
  client.exec("CREATE TEMP TABLE copy_spoof (v text)")
  client.exec("CREATE FUNCTION pg_temp.copy_spoof_stmt() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'COPY from stdin failed: COPY FROM STDIN is not supported' USING ERRCODE = '57014'; END; $$")
  client.exec("CREATE TRIGGER tr_copy_spoof BEFORE INSERT ON copy_spoof FOR EACH STATEMENT EXECUTE FUNCTION pg_temp.copy_spoof_stmt()")
  ok = false
  begin
    client.exec_params("COPY copy_spoof FROM STDIN", [])
  rescue PG::QueryCanceled => error
    ok = error.class.to_s == "PG::QueryCanceled" &&
         error.result.error_field(PG::PG_DIAG_SQLSTATE) == "57014" &&
         error.result.error_field(PG::PG_DIAG_SOURCE_FUNCTION) == "exec_stmt_raise"
  end
  live_copy_check("trigger_spoof_57014_params", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                                live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Slow failing trigger: client's CopyFail + Sync + Close + Sync arrive before error.
  client.exec("CREATE TEMP TABLE copy_slow (v text)")
  client.exec("CREATE FUNCTION pg_temp.copy_slow_stmt() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_sleep(0.1); RAISE EXCEPTION 'slow trigger boom' USING ERRCODE = 'P0001'; END; $$")
  client.exec("CREATE TRIGGER tr_copy_slow BEFORE INSERT ON copy_slow FOR EACH STATEMENT EXECUTE FUNCTION pg_temp.copy_slow_stmt()")
  ok = live_copy_server_error("PG::ServerError", "P0001") { client.exec_params("COPY copy_slow FROM STDIN", []) }
  live_copy_check("trigger_slow_params_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                                 live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Dedicated slow trigger hitting statement_timeout raises PG::QueryCanceled (57014),
  # not FeatureNotSupported. Give Parse, Bind, and trigger entry a 300 ms budget against
  # a 2 s sleep, and check PG_DIAG_CONTEXT for copy_timeout_stmt plus
  # PG_DIAG_SOURCE_FUNCTION == ProcessInterrupts so a pre-trigger timeout cannot pass.
  client.exec("CREATE TEMP TABLE copy_timeout (v text)")
  client.exec("CREATE FUNCTION pg_temp.copy_timeout_stmt() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_sleep(2); RAISE EXCEPTION 'timeout trigger did not cancel' USING ERRCODE = 'P0001'; END; $$")
  client.exec("CREATE TRIGGER tr_copy_timeout BEFORE INSERT ON copy_timeout FOR EACH STATEMENT EXECUTE FUNCTION pg_temp.copy_timeout_stmt()")
  client.exec("SET statement_timeout = 300")
  ok = false
  begin
    client.exec_params("COPY copy_timeout FROM STDIN", [])
  rescue PG::QueryCanceled => error
    ok = error.class.to_s == "PG::QueryCanceled" &&
         error.result.error_field(PG::PG_DIAG_SQLSTATE) == "57014" &&
         error.result.error_field(PG::PG_DIAG_SOURCE_FUNCTION) == "ProcessInterrupts" &&
         error.result.error_field(PG::PG_DIAG_CONTEXT).to_s.include?("copy_timeout_stmt")
  end
  client.exec("SET statement_timeout = 5000")
  live_copy_check("trigger_timeout_57014_params", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                                  live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Failing statement trigger inside transactions across exec, exec_params, exec_prepared.
  client.exec("BEGIN")
  ok = live_copy_server_error("PG::ServerError", "P0001") { client.exec("COPY copy_trig FROM STDIN") }
  st_after = client.transaction_status
  client.exec("ROLLBACK")
  live_copy_check("tx_trigger_exec_copy_in", ok && st_after == PG::PQTRANS_INERROR &&
                                             client.transaction_status == PG::PQTRANS_IDLE &&
                                             live_copy_three_followups(client, PG::PQTRANS_IDLE))

  client.exec("BEGIN")
  ok = live_copy_server_error("PG::ServerError", "P0001") { client.exec_params("COPY copy_trig FROM STDIN", []) }
  st_after = client.transaction_status
  client.exec("ROLLBACK")
  live_copy_check("tx_trigger_params_copy_in", ok && st_after == PG::PQTRANS_INERROR &&
                                               client.transaction_status == PG::PQTRANS_IDLE &&
                                               live_copy_three_followups(client, PG::PQTRANS_IDLE))

  client.exec("BEGIN")
  ok = live_copy_server_error("PG::ServerError", "P0001") { client.exec_prepared("live_copy_trig", []) }
  st_after = client.transaction_status
  client.exec("ROLLBACK")
  live_copy_check("tx_trigger_prepared_copy_in", ok && st_after == PG::PQTRANS_INERROR &&
                                                 client.transaction_status == PG::PQTRANS_IDLE &&
                                                 live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Savepoint recovery after failing statement trigger on extended COPY FROM STDIN.
  client.exec("BEGIN")
  client.exec("SAVEPOINT sp_trig")
  ok = live_copy_server_error("PG::ServerError", "P0001") { client.exec_params("COPY copy_trig FROM STDIN", []) }
  st_after = client.transaction_status
  client.exec("ROLLBACK TO SAVEPOINT sp_trig")
  live_copy_check("tx_trigger_savepoint", ok && st_after == PG::PQTRANS_INERROR &&
                                          client.transaction_status == PG::PQTRANS_INTRANS &&
                                          live_copy_three_followups(client, PG::PQTRANS_INTRANS))
  client.exec("COMMIT")
  live_copy_check("tx_trigger_savepoint_commit", client.transaction_status == PG::PQTRANS_IDLE)

  # Close("P", "") closed only the unnamed portal: execute live_copy_trig before
  # closing to prove it survived, close it, then confirm re-executing raises 26000.
  still_there = live_copy_server_error("PG::ServerError", "P0001") do
    client.exec_prepared("live_copy_trig", [])
  end
  client.close_prepared("live_copy_trig")
  gone = live_copy_server_error("PG::InvalidSqlStatementName", "26000") do
    client.exec_prepared("live_copy_trig", [])
  end
  live_copy_check("trigger_prepared_closed", still_there && gone &&
                                             client.transaction_status == PG::PQTRANS_IDLE &&
                                             live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # COPY TO STDOUT inside a transaction drains cleanly and keeps the transaction open.
  client.exec("BEGIN")
  ok = live_copy_refused(LIVE_COPY_OUT_MSG) { client.exec("COPY copy_items TO STDOUT") }
  live_copy_check("tx_exec_copy_out", ok && client.transaction_status == PG::PQTRANS_INTRANS &&
                                      live_copy_three_followups(client, PG::PQTRANS_INTRANS))
  ok = live_copy_refused(LIVE_COPY_OUT_MSG) { client.exec_params("COPY copy_items TO STDOUT", []) }
  live_copy_check("tx_params_copy_out", ok && client.transaction_status == PG::PQTRANS_INTRANS &&
                                        live_copy_three_followups(client, PG::PQTRANS_INTRANS))
  ok = live_copy_refused(LIVE_COPY_OUT_MSG) { client.exec_prepared("live_copy_out", []) }
  live_copy_check("tx_prepared_copy_out", ok && client.transaction_status == PG::PQTRANS_INTRANS &&
                                          live_copy_three_followups(client, PG::PQTRANS_INTRANS))
  client.exec("COMMIT")
  live_copy_check("tx_copy_out_commit", client.transaction_status == PG::PQTRANS_IDLE)

  # COPY FROM STDIN inside a transaction sends CopyFail, aborting the transaction (PQTRANS_INERROR).
  client.exec("BEGIN")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec("COPY copy_items FROM STDIN") }
  st_after = client.transaction_status
  aborted = false
  begin
    client.exec("SELECT 1")
  rescue PG::InFailedSqlTransaction
    aborted = true
  end
  live_copy_check("tx_exec_copy_in", ok && st_after == PG::PQTRANS_INERROR &&
                                     client.transaction_status == PG::PQTRANS_INERROR && aborted)
  client.exec("ROLLBACK")
  live_copy_check("tx_exec_copy_in_recover", client.transaction_status == PG::PQTRANS_IDLE &&
                                             live_copy_three_followups(client, PG::PQTRANS_IDLE))

  client.exec("BEGIN")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec_params("COPY copy_items FROM STDIN", []) }
  live_copy_check("tx_params_copy_in", ok && client.transaction_status == PG::PQTRANS_INERROR)
  client.exec("ROLLBACK")
  live_copy_check("tx_params_copy_in_recover", client.transaction_status == PG::PQTRANS_IDLE &&
                                               live_copy_three_followups(client, PG::PQTRANS_IDLE))

  client.exec("BEGIN")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec_prepared("live_copy_in", []) }
  live_copy_check("tx_prepared_copy_in", ok && client.transaction_status == PG::PQTRANS_INERROR)
  client.exec("ROLLBACK")
  live_copy_check("tx_prepared_copy_in_recover", client.transaction_status == PG::PQTRANS_IDLE &&
                                                 live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Savepoint recovery after COPY FROM STDIN inside a transaction.
  client.exec("BEGIN")
  client.exec("SAVEPOINT sp_copy")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec("COPY copy_items FROM STDIN") }
  live_copy_check("tx_savepoint_copy_in", ok && client.transaction_status == PG::PQTRANS_INERROR)
  client.exec("ROLLBACK TO SAVEPOINT sp_copy")
  live_copy_check("tx_savepoint_recover", client.transaction_status == PG::PQTRANS_INTRANS &&
                                          live_copy_three_followups(client, PG::PQTRANS_INTRANS))
  client.exec("COMMIT")

  client.close_prepared("live_copy_out")
  client.close_prepared("live_copy_in")

  # Large (>64 KiB), binary, zero-row, mid-stream error (simple & extended), and batches.
  ok = live_copy_refused(LIVE_COPY_OUT_MSG) do
    client.exec("COPY (SELECT g, repeat('x', 64) FROM generate_series(1, 2000) AS g) TO STDOUT")
  end
  live_copy_check("large_copy_out", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                    live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_refused(LIVE_COPY_OUT_MSG) do
    client.exec("COPY copy_items TO STDOUT WITH (FORMAT binary)")
  end
  live_copy_check("binary_copy_out", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                     live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_refused(LIVE_COPY_OUT_MSG) do
    client.exec("COPY (SELECT 1 WHERE false) TO STDOUT")
  end
  live_copy_check("empty_copy_out", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                    live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # Mid-stream COPY OUT error and post-COPY OUT batch error surface PG::DivisionByZero (22012).
  client.exec("BEGIN")
  ok = live_copy_server_error("PG::DivisionByZero", "22012") do
    client.exec("COPY (SELECT 1 / x FROM (VALUES (1), (0)) AS v(x)) TO STDOUT")
  end
  live_copy_check("mid_error_copy_out", ok && client.transaction_status == PG::PQTRANS_INERROR)
  client.exec("ROLLBACK")
  live_copy_check("mid_error_recover", client.transaction_status == PG::PQTRANS_IDLE &&
                                       live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_server_error("PG::DivisionByZero", "22012") do
    client.exec_params("COPY (SELECT 1 / x FROM (VALUES (1), (0)) AS v(x)) TO STDOUT", [])
  end
  live_copy_check("mid_error_params_copy_out", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                               live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_server_error("PG::DivisionByZero", "22012") do
    client.exec("COPY copy_items TO STDOUT; SELECT 1 / 0")
  end
  live_copy_check("batch_copy_out_error", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                          live_copy_three_followups(client, PG::PQTRANS_IDLE))

  client.exec("BEGIN")
  ok = live_copy_server_error("PG::DivisionByZero", "22012") do
    client.exec("COPY copy_items TO STDOUT; SELECT 1 / 0")
  end
  st_after = client.transaction_status
  client.exec("ROLLBACK")
  live_copy_check("tx_batch_copy_out_error", ok && st_after == PG::PQTRANS_INERROR &&
                                             client.transaction_status == PG::PQTRANS_IDLE &&
                                             live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_refused(LIVE_COPY_OUT_MSG) do
    client.exec("SELECT 1; COPY copy_items TO STDOUT; SELECT 2")
  end
  live_copy_check("batch_copy_out", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                    live_copy_three_followups(client, PG::PQTRANS_IDLE))

  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") do
    client.exec("SELECT 1; COPY copy_items FROM STDIN; SELECT 2")
  end
  live_copy_check("batch_copy_in", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                   live_copy_three_followups(client, PG::PQTRANS_IDLE))

  # None of the refused COPY FROM STDIN calls altered the table.
  live_copy_check("table_unchanged", client.exec("SELECT count(*) FROM copy_items").getvalue(0, 0) == "2")
end
