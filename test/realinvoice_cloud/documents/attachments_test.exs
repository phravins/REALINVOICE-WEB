defmodule RealinvoiceCloud.AttachmentsTest do
  use RealinvoiceCloudWeb.ConnCase, async: false

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Documents.Attachments
  alias RealinvoiceCloud.Purchases

  setup do
    %{bill: bill_fixture()}
  end

  defp upload(name, bytes) do
    path = Path.join(System.tmp_dir!(), "upload-#{System.unique_integer([:positive])}")
    File.write!(path, bytes)
    %{path: path, client_name: name}
  end

  test "a PDF is stored privately, outside the web root", %{bill: bill} do
    {:ok, attachment} =
      Purchases.add_attachment(owner_scope(), bill, upload("vendor bill.pdf", "%PDF-1.7 test"))

    path = Attachments.file_path(attachment)
    assert File.read!(path) == "%PDF-1.7 test"
    refute path =~ "priv/static"
    refute attachment.storage_key =~ "vendor"
    assert attachment.content_type == "application/pdf"
  end

  test "the type is decided by the bytes, not the name", %{bill: bill} do
    assert {:error, msg} =
             Purchases.add_attachment(
               owner_scope(),
               bill,
               upload("bill.pdf", "<script>alert(1)</script>")
             )

    assert msg =~ "only PDF"

    png = <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0>>
    assert {:error, msg} = Purchases.add_attachment(owner_scope(), bill, upload("bill.pdf", png))
    assert msg =~ "do not match"
  end

  test "path parts in the filename are dropped", %{bill: bill} do
    {:ok, a} =
      Purchases.add_attachment(owner_scope(), bill, upload("../../etc/passwd.pdf", "%PDF-1"))

    assert a.filename == "passwd.pdf"
  end

  test "only roles that see purchases can download it", %{conn: conn, bill: bill} do
    {:ok, a} = Purchases.add_attachment(owner_scope(), bill, upload("b.pdf", "%PDF-1.4"))

    billing = log_in_user(conn, user_fixture(%{role: "billing"}))
    assert get(billing, ~p"/attachments/#{a}").status == 403

    accountant = log_in_user(build_conn(), user_fixture(%{role: "accountant"}))
    resp = get(accountant, ~p"/attachments/#{a}")
    assert resp.status == 200
    assert [disposition] = get_resp_header(resp, "content-disposition")
    assert disposition =~ "attachment"
    assert get_resp_header(resp, "x-content-type-options") == ["nosniff"]

    assert build_conn() |> get(~p"/attachments/#{a}") |> redirected_to() == "/users/log-in"
  end
end
