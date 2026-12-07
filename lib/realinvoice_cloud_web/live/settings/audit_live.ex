defmodule RealinvoiceCloudWeb.Settings.AuditLive do
  @moduledoc """
  The audit trail, read-only: who did what, when, and from where. Owner and
  accountant.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_audit}}

  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloudWeb.SettingsShell

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Audit log")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = %{
      action: params["action"],
      actor: params["actor"],
      from: parse_date(params["from"]),
      to: parse_date(params["to"])
    }

    {:noreply,
     socket
     |> assign(:params, Map.take(params, ~w(action actor from to)))
     |> assign(:events, Audit.list_events(filters))}
  end

  @impl true
  def handle_event("filter", params, socket) do
    params = params |> Map.take(~w(action actor from to)) |> Enum.reject(fn {_, v} -> v == "" end)
    {:noreply, push_patch(socket, to: ~p"/settings/audit?#{params}")}
  end

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_date(_), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <SettingsShell.shell flash={@flash} current_scope={@current_scope} tab={:audit}>
      <form id="audit-filters" phx-change="filter" class="mb-5 flex flex-wrap items-end gap-3">
        <div class="space-y-1.5">
          <label for="audit-actor" class="text-sm font-medium">Who</label>
          <.input
            id="audit-actor"
            name="actor"
            value={@params["actor"]}
            placeholder="email or desk:"
            phx-debounce="300"
          />
        </div>

        <div class="space-y-1.5">
          <label for="audit-action" class="text-sm font-medium">What</label>
          <.select_input id="audit-action" name="action" value={@params["action"]} prompt="Everything">
            <option
              :for={
                {label, prefix} <- [
                  {"Invoices", "invoice."},
                  {"Receipts", "receipt."},
                  {"Purchase bills", "bill."},
                  {"Payments", "payment."},
                  {"Customers", "customer."},
                  {"Vendors", "vendor."},
                  {"Items", "item."},
                  {"Users", "user."},
                  {"Sign-ins", "auth."},
                  {"Billing desks", "node."},
                  {"Desk sync", "sync."},
                  {"Company & locking", "company."},
                  {"Period lock", "period."},
                  {"Exports & backup", "export."}
                ]
              }
              value={prefix}
              selected={@params["action"] == prefix}
            >
              {label}
            </option>
          </.select_input>
        </div>

        <div class="space-y-1.5">
          <label for="audit-from" class="text-sm font-medium">From</label>
          <.input id="audit-from" type="date" name="from" value={@params["from"]} />
        </div>

        <div class="space-y-1.5">
          <label for="audit-to" class="text-sm font-medium">To</label>
          <.input id="audit-to" type="date" name="to" value={@params["to"]} />
        </div>
      </form>

      <div :if={@events != []} class="overflow-x-auto rounded-lg border border-border">
        <.table id="audit-events">
          <.table_header>
            <.table_row>
              <.sno_head />
              <.table_head icon="hero-clock">When</.table_head>

              <.table_head icon="hero-user">Who</.table_head>

              <.table_head icon="hero-bolt">What</.table_head>

              <.table_head icon="hero-globe-alt">From</.table_head>
            </.table_row>
          </.table_header>

          <.table_body>
            <.table_row :for={event <- @events} id={"event-#{event.id}"}>
              <.sno_cell />
              <.table_cell class="whitespace-nowrap text-muted-foreground">
                {datetime(event.inserted_at)}
              </.table_cell>

              <.table_cell class="whitespace-nowrap">{event.actor_label}</.table_cell>

              <.table_cell>
                <span>{event.summary || event.action}</span>
                <span class="block text-xs text-tertiary-foreground">
                  {event.action}<span :if={event.entity_type}> · {event.entity_type} #{event.entity_id}</span>
                </span>
              </.table_cell>

              <.table_cell class="whitespace-nowrap text-xs text-tertiary-foreground">
                {event.ip || "—"}
              </.table_cell>
            </.table_row>
          </.table_body>
        </.table>
      </div>

      <.empty_state
        :if={@events == []}
        icon="hero-clipboard-document-list"
        title="Nothing recorded"
        message="No event matches these filters."
      />
    </SettingsShell.shell>
    """
  end
end
