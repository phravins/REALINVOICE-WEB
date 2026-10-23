defmodule RealinvoiceCloudWeb.Settings.PeriodsLive do
  @moduledoc """
  Financial years and period locking. Owner only.

  Closing a year, or locking the books up to a date, stops anyone changing an
  office document dated in that period — the figures already given to the
  accountant or filed stay as they were.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :lock_period}}

  alias RealinvoiceCloud.Company
  alias RealinvoiceCloudWeb.SettingsShell

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Years & locking") |> load()}
  end

  defp load(socket) do
    socket
    |> assign(:years, Company.list_financial_years())
    |> assign(:lock_date, Company.books_locked_until())
  end

  @impl true
  def handle_event("lock", %{"date" => value}, socket) do
    date =
      case Date.from_iso8601(value || "") do
        {:ok, date} -> date
        _ -> nil
      end

    case Company.lock_books_until(socket.assigns.current_scope, date) do
      {:ok, _profile} ->
        message = if date, do: "Books locked up to #{date(date)}.", else: "Books unlocked."
        {:noreply, socket |> load() |> put_flash(:info, message)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event(event, %{"id" => id}, socket) when event in ["close", "reopen"] do
    year = Enum.find(socket.assigns.years, &(to_string(&1.id) == id))

    result =
      if event == "close",
        do: Company.close_financial_year(socket.assigns.current_scope, year),
        else: Company.reopen_financial_year(socket.assigns.current_scope, year)

    case result do
      {:ok, saved} ->
        {:noreply, socket |> load() |> put_flash(:info, "FY #{saved.label} #{saved.status}.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <SettingsShell.shell flash={@flash} current_scope={@current_scope} tab={:periods}>
      <section class="mb-10">
        <.section_heading
          title="Lock the books"
          description="Office documents dated on or before this date can no longer be raised, edited or cancelled. Desk invoices still sync, flagged as arriving after the lock."
        />
        <form id="lock-form" phx-submit="lock" class="flex flex-wrap items-end gap-3">
          <div class="space-y-1.5">
            <label for="lock-date" class="text-sm font-medium">Locked up to</label>
            <.input
              id="lock-date"
              type="date"
              name="date"
              value={@lock_date && Date.to_iso8601(@lock_date)}
            />
          </div>
          <.button type="submit" size="sm">Save lock date</.button>
          <.button
            :if={@lock_date}
            type="submit"
            name="date"
            value=""
            size="sm"
            variant="ghost"
            data-confirm="Unlock the books? Past documents become editable again."
            data-confirm-tone="danger"
            data-confirm-ok="Unlock books"
          >
            Unlock
          </.button>
        </form>
      </section>

      <section>
        <.section_heading
          title="Financial years"
          description="April to March. Close a year once its GST returns are filed."
        />
        <div class="overflow-x-auto rounded-lg border border-border">
          <.table id="financial-years">
            <.table_header>
              <.table_row>
                <.sno_head />
                <.table_head>Year</.table_head>

                <.table_head>Period</.table_head>

                <.table_head>Status</.table_head>

                <.table_head><span class="sr-only">Action</span></.table_head>
              </.table_row>
            </.table_header>

            <.table_body>
              <.table_row :for={year <- @years} id={"fy-#{year.id}"}>
                <.sno_cell />
                <.table_cell class="font-medium">FY {year.label}</.table_cell>

                <.table_cell>{date(year.starts_on)} – {date(year.ends_on)}</.table_cell>

                <.table_cell>
                  <span :if={year.status == "open"} class="text-muted-foreground">Open</span>
                  <span :if={year.status == "closed"}>
                    Closed {datetime(year.closed_at)}
                    <span class="text-xs text-tertiary-foreground">by {year.closed_by}</span>
                  </span>
                </.table_cell>

                <.table_cell class="text-right">
                  <.button
                    :if={year.status == "open"}
                    size="sm"
                    variant="outline"
                    phx-click="close"
                    phx-value-id={year.id}
                    data-confirm={"Close FY #{year.label}? Every office document in it becomes read-only."}
                    data-confirm-tone="danger"
                    data-confirm-ok="Close year"
                  >
                    Close year
                  </.button>

                  <.button
                    :if={year.status == "closed"}
                    size="sm"
                    variant="ghost"
                    phx-click="reopen"
                    phx-value-id={year.id}
                    data-confirm={"Reopen FY #{year.label}? This is recorded in the audit log."}
                    data-confirm-ok="Reopen year"
                  >
                    Reopen
                  </.button>
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </div>
      </section>
    </SettingsShell.shell>
    """
  end
end
