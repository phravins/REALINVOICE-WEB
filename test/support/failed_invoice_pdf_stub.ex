defmodule RealinvoiceCloudWeb.FailedInvoicePdfStub do
  @moduledoc false
  def generate(_html), do: {:error, :render_failed}
end
