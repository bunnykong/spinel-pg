# Live PostgreSQL COPY refusal cases, runnable under Spinel and CRuby.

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

def run_live_copy(client)
  client.exec("CREATE TEMP TABLE copy_items (id integer, label text)")
  client.exec("INSERT INTO copy_items VALUES (1, 'alpha'), (2, 'beta')")
  client.exec("SET statement_timeout = 400")

  # Simple query: COPY TO STDOUT and COPY FROM STDIN both refuse and stay usable.
  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") { client.exec("COPY copy_items TO STDOUT") }
  live_copy_check("exec_copy_out", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                   client.exec("SELECT 1").getvalue(0, 0) == "1")

  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec("COPY copy_items FROM STDIN") }
  live_copy_check("exec_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                  client.exec("SELECT 1").getvalue(0, 0) == "1")

  # Extended query: exec_params for both directions.
  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") { client.exec_params("COPY copy_items TO STDOUT", []) }
  live_copy_check("params_copy_out", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                     client.exec_params("SELECT $1::int", ["1"]).getvalue(0, 0) == "1")

  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec_params("COPY copy_items FROM STDIN", []) }
  live_copy_check("params_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                    client.exec_params("SELECT $1::int", ["1"]).getvalue(0, 0) == "1")

  # Extended query: prepared statements for both directions.
  client.prepare("live_copy_out", "COPY copy_items TO STDOUT")
  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") { client.exec_prepared("live_copy_out", []) }
  live_copy_check("prepared_copy_out", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                       client.exec("SELECT 1").getvalue(0, 0) == "1")

  client.prepare("live_copy_in", "COPY copy_items FROM STDIN")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec_prepared("live_copy_in", []) }
  live_copy_check("prepared_copy_in", ok && client.ready? && client.transaction_status == PG::PQTRANS_IDLE &&
                                      client.exec("SELECT 1").getvalue(0, 0) == "1")

  # COPY TO STDOUT inside a transaction drains cleanly and keeps the transaction open.
  client.exec("BEGIN")
  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") { client.exec("COPY copy_items TO STDOUT") }
  live_copy_check("tx_exec_copy_out", ok && client.transaction_status == PG::PQTRANS_INTRANS &&
                                      client.exec("SELECT 1").getvalue(0, 0) == "1")
  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") { client.exec_params("COPY copy_items TO STDOUT", []) }
  live_copy_check("tx_params_copy_out", ok && client.transaction_status == PG::PQTRANS_INTRANS &&
                                        client.exec("SELECT 1").getvalue(0, 0) == "1")
  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") { client.exec_prepared("live_copy_out", []) }
  live_copy_check("tx_prepared_copy_out", ok && client.transaction_status == PG::PQTRANS_INTRANS &&
                                          client.exec("SELECT 1").getvalue(0, 0) == "1")
  client.exec("COMMIT")
  live_copy_check("tx_copy_out_commit", client.transaction_status == PG::PQTRANS_IDLE)

  # COPY FROM STDIN inside a transaction sends CopyFail, aborting the transaction (PQTRANS_INERROR).
  client.exec("BEGIN")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec("COPY copy_items FROM STDIN") }
  aborted = false
  begin
    client.exec("SELECT 1")
  rescue PG::InFailedSqlTransaction
    aborted = true
  end
  live_copy_check("tx_exec_copy_in", ok && client.transaction_status == PG::PQTRANS_INERROR && aborted)
  client.exec("ROLLBACK")
  live_copy_check("tx_exec_copy_in_recover", client.transaction_status == PG::PQTRANS_IDLE &&
                                             client.exec("SELECT 1").getvalue(0, 0) == "1")

  client.exec("BEGIN")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec_params("COPY copy_items FROM STDIN", []) }
  live_copy_check("tx_params_copy_in", ok && client.transaction_status == PG::PQTRANS_INERROR)
  client.exec("ROLLBACK")
  live_copy_check("tx_params_copy_in_recover", client.transaction_status == PG::PQTRANS_IDLE &&
                                               client.exec("SELECT 1").getvalue(0, 0) == "1")

  client.exec("BEGIN")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec_prepared("live_copy_in", []) }
  live_copy_check("tx_prepared_copy_in", ok && client.transaction_status == PG::PQTRANS_INERROR)
  client.exec("ROLLBACK")
  live_copy_check("tx_prepared_copy_in_recover", client.transaction_status == PG::PQTRANS_IDLE &&
                                                 client.exec("SELECT 1").getvalue(0, 0) == "1")

  # Savepoint recovery after COPY FROM STDIN inside a transaction.
  client.exec("BEGIN")
  client.exec("SAVEPOINT sp_copy")
  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") { client.exec("COPY copy_items FROM STDIN") }
  live_copy_check("tx_savepoint_copy_in", ok && client.transaction_status == PG::PQTRANS_INERROR)
  client.exec("ROLLBACK TO SAVEPOINT sp_copy")
  live_copy_check("tx_savepoint_recover", client.transaction_status == PG::PQTRANS_INTRANS &&
                                          client.exec("SELECT 1").getvalue(0, 0) == "1")
  client.exec("COMMIT")

  client.close_prepared("live_copy_out")
  client.close_prepared("live_copy_in")

  # Large (>64 KiB), binary, zero-row, mid-stream error, and multi-statement COPY.
  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") do
    client.exec("COPY (SELECT g, repeat('x', 64) FROM generate_series(1, 2000) AS g) TO STDOUT")
  end
  live_copy_check("large_copy_out", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                    client.exec("SELECT 1").getvalue(0, 0) == "1")

  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") do
    client.exec("COPY copy_items TO STDOUT WITH (FORMAT binary)")
  end
  live_copy_check("binary_copy_out", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                     client.exec("SELECT 1").getvalue(0, 0) == "1")

  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") do
    client.exec("COPY (SELECT 1 WHERE false) TO STDOUT")
  end
  live_copy_check("empty_copy_out", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                    client.exec("SELECT 1").getvalue(0, 0) == "1")

  client.exec("BEGIN")
  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") do
    client.exec("COPY (SELECT 1 / x FROM (VALUES (1), (0)) AS v(x)) TO STDOUT")
  end
  live_copy_check("mid_error_copy_out", ok && client.transaction_status == PG::PQTRANS_INERROR)
  client.exec("ROLLBACK")
  live_copy_check("mid_error_recover", client.transaction_status == PG::PQTRANS_IDLE &&
                                       client.exec("SELECT 1").getvalue(0, 0) == "1")

  ok = live_copy_refused("pg: COPY TO STDOUT is not supported") do
    client.exec("SELECT 1; COPY copy_items TO STDOUT; SELECT 2")
  end
  live_copy_check("batch_copy_out", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                    client.exec("SELECT 1").getvalue(0, 0) == "1")

  ok = live_copy_refused("pg: COPY FROM STDIN is not supported") do
    client.exec("SELECT 1; COPY copy_items FROM STDIN; SELECT 2")
  end
  live_copy_check("batch_copy_in", ok && client.transaction_status == PG::PQTRANS_IDLE &&
                                   client.exec("SELECT 1").getvalue(0, 0) == "1")

  # None of the refused COPY FROM STDIN calls altered the table.
  live_copy_check("table_unchanged", client.exec("SELECT count(*) FROM copy_items").getvalue(0, 0) == "2")
end
