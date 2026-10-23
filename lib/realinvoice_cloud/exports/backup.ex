defmodule RealinvoiceCloud.Exports.Backup do
  @moduledoc """
  The owner's full data export: every business table as CSV, plus the
  purchase-bill attachments, in one ZIP.

  Secrets are never exported: password hashes, session tokens, desk API token
  hashes and signing secrets are left out column by column, and the token
  tables are left out entirely. This is a portable copy for safekeeping and
  for moving to an accountant's system — a full restore is done with
  `pg_dump`/`pg_restore` (see the README).
  """

  alias RealinvoiceCloud.Documents.Attachments
  alias RealinvoiceCloud.Exports.Csv
  alias RealinvoiceCloud.Repo

  @tables ~w(company_profiles financial_years number_series users customers items invoices
             invoice_lines credit_notes credit_note_lines receipts receipt_allocations vendors
             expense_categories purchase_bills purchase_bill_lines vendor_payments
             payment_allocations attachments nodes audit_events)

  @secret_columns ~w(hashed_password token token_hash signing_secret_encrypted
                     previous_token_hash previous_signing_secret_encrypted)

  def tables, do: @tables

  @doc "The ZIP as a binary, and a suggested filename."
  def build(today \\ Date.utc_today()) do
    stamp = Date.to_iso8601(today)

    table_files =
      Enum.map(@tables, fn table -> {~c"data/#{table}.csv", table_csv(table)} end)

    attachment_files =
      "SELECT id, storage_key, filename FROM attachments ORDER BY id"
      |> Repo.query!()
      |> Map.fetch!(:rows)
      |> Enum.flat_map(fn [id, key, filename] ->
        path = Attachments.file_path(key)

        case File.read(path) do
          {:ok, bytes} -> [{~c"attachments/#{id}-#{filename}", bytes}]
          _ -> []
        end
      end)

    manifest =
      Jason.encode_to_iodata!(%{
        created_on: stamp,
        tables: @tables,
        attachments: length(attachment_files),
        excluded_columns: @secret_columns
      })

    {:ok, {_name, zip}} =
      :zip.create(
        ~c"realinvoice-backup-#{stamp}.zip",
        [{~c"manifest.json", IO.iodata_to_binary(manifest)} | table_files ++ attachment_files],
        [:memory]
      )

    {zip, "realinvoice-backup-#{stamp}.zip"}
  end

  defp table_csv(table) do
    %{columns: columns, rows: rows} = Repo.query!("SELECT * FROM #{table} ORDER BY id")
    keep = columns |> Enum.with_index() |> Enum.reject(fn {c, _} -> c in @secret_columns end)

    Csv.encode(%{
      columns: Enum.map(keep, fn {c, _} -> {c, :text} end),
      rows: Enum.map(rows, fn row -> Enum.map(keep, fn {_, i} -> cell(Enum.at(row, i)) end) end)
    })
  end

  defp cell(%NaiveDateTime{} = d), do: NaiveDateTime.to_iso8601(d)
  defp cell(%DateTime{} = d), do: DateTime.to_iso8601(d)
  defp cell(map) when is_map(map) and not is_struct(map), do: Jason.encode!(map)
  defp cell(value), do: value
end
