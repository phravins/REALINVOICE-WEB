defmodule RealinvoiceCloud.Documents.InvoicePdf do
  @moduledoc """
  Renders a self-contained invoice with a locally installed headless Chromium
  browser. No invoice data is sent to an external PDF service.

  Set INVOICE_PDF_BROWSER (or :invoice_pdf_browser) to the executable in a
  deployment. Chrome, Chromium and Edge are discovered automatically locally.
  Each request has an isolated temporary directory and a bounded render time.
  """

  require Logger

  @timeout 20_000

  def available?, do: not is_nil(browser())

  def filename(invoice) do
    "RealInvoice-#{safe_part(invoice.store_node_id)}-#{safe_part(invoice.invoice_no)}.pdf"
  end

  def generate(html, opts \\ []) when is_binary(html) do
    case Keyword.get(opts, :browser, browser()) do
      nil -> {:error, :browser_unavailable}
      executable -> render(html, executable)
    end
  end

  defp render(html, executable) do
    directory =
      Path.join(
        System.tmp_dir!(),
        "realinvoice-pdf-#{Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)}"
      )

    File.mkdir!(directory)
    File.chmod!(directory, 0o700)

    try do
      source = Path.join(directory, "invoice.html")
      output = Path.join(directory, "invoice.pdf")
      File.write!(source, html)

      with :ok <- run_browser(executable, source, output, directory),
           {:ok, <<"%PDF-", _rest::binary>> = pdf} <- File.read(output) do
        {:ok, pdf}
      else
        {:error, reason} -> {:error, reason}
        _ -> {:error, :invalid_pdf}
      end
    rescue
      error in [ErlangError, File.Error, ArgumentError] ->
        Logger.warning("Invoice PDF rendering failed: #{inspect(error.__struct__)}")
        {:error, :render_failed}
    after
      # Only this request's randomly named directory is removed.
      case File.rm_rf(directory) do
        {:ok, _} ->
          :ok

        {:error, reason, _path} ->
          Logger.warning("Invoice PDF temporary cleanup failed: #{inspect(reason)}")
      end
    end
  end

  defp run_browser(executable, source, output, directory) do
    args = [
      "--headless",
      "--disable-gpu",
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-extensions",
      "--disable-background-networking",
      "--disable-component-update",
      "--disable-sync",
      "--disable-dev-shm-usage",
      "--no-pdf-header-footer",
      "--timeout=10000",
      "--user-data-dir=#{Path.join(directory, "browser")}",
      "--print-to-pdf=#{output}",
      file_url(source)
    ]

    port =
      Port.open({:spawn_executable, executable}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        :hide,
        args: args
      ])

    deadline = System.monotonic_time(:millisecond) + @timeout

    try do
      await_browser(port, deadline)
    after
      if Port.info(port) do
        stop_browser(port)
      end
    end
  end

  defp await_browser(port, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, _output}} -> await_browser(port, deadline)
      {^port, {:exit_status, 0}} -> :ok
      {^port, {:exit_status, _status}} -> {:error, :render_failed}
    after
      remaining -> {:error, :render_timeout}
    end
  end

  defp stop_browser(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} ->
        case :os.type() do
          {:win32, _} ->
            System.cmd("taskkill", ["/PID", Integer.to_string(pid), "/T", "/F"],
              stderr_to_stdout: true
            )

          _ ->
            System.cmd("kill", ["-TERM", Integer.to_string(pid)], stderr_to_stdout: true)
        end

      nil ->
        :ok
    end

    if Port.info(port), do: Port.close(port)
  end

  defp file_url(path) do
    "file:///" <> URI.encode(path |> String.replace("\\", "/") |> String.trim_leading("/"))
  end

  defp browser do
    configured = Application.get_env(:realinvoice_cloud, :invoice_pdf_browser)

    candidates = [
      configured,
      System.find_executable("google-chrome"),
      System.find_executable("chromium"),
      System.find_executable("chromium-browser"),
      System.find_executable("chrome"),
      System.find_executable("msedge"),
      "C:/Program Files/Google/Chrome/Application/chrome.exe",
      "C:/Program Files (x86)/Google/Chrome/Application/chrome.exe",
      "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    ]

    if configured do
      if File.regular?(configured), do: configured, else: nil
    else
      Enum.find(candidates, &(is_binary(&1) and File.regular?(&1)))
    end
  end

  defp safe_part(value) do
    value
    |> to_string()
    |> String.replace(~r/[^a-zA-Z0-9._-]+/, "-")
    |> String.replace(~r/^[.-]+|[.-]+$/, "")
    |> String.slice(0, 80)
  end
end
