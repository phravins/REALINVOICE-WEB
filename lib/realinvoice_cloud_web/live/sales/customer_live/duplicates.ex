defmodule RealinvoiceCloudWeb.Sales.CustomerLive.Duplicates do
  @moduledoc """
  Customers that share a mobile number — usually one person recorded at two
  billing desks, or at a desk and in the office.

  Nothing here merges on its own: two records can genuinely be two people
  sharing a phone. The owner looks at each group and picks the record to keep;
  the others' invoices and receipts move to it (`Sales.merge_customers/3`), and
  every billing desk is told on its next sync.

  Anyone who can see sales can see the groups; only the owner can merge.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_sales}}

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Customer
  alias RealinvoiceCloud.Repo

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Possible duplicates") |> load()}
  end

  defp load(socket) do
    groups = Sales.duplicate_customer_groups()
    assign(socket, groups: groups, count: length(groups))
  end

  @impl true
  def handle_event("keep", %{"id" => id, "mobile" => mobile}, socket) do
    scope = socket.assigns.current_scope
    group = Enum.find(socket.assigns.groups, &(&1.mobile == mobile))
    survivor = group && Enum.find(group.customers, &(to_string(&1.customer.id) == id))

    with true <- can?(scope, :delete_records) || {:error, :forbidden},
         %{} <- survivor || {:error, :not_found},
         {:ok, kept} <- merge_all(scope, survivor.customer, group.customers) do
      {:noreply,
       socket
       |> load()
       |> put_flash(
         :info,
         "Merged into #{kept.name}. Billing desks will follow on their next sync."
       )}
    else
      {:error, reason} when is_atom(reason) ->
        {:noreply, socket |> load() |> put_flash(:error, refusal(reason))}

      {:error, _changeset} ->
        {:noreply, socket |> load() |> put_flash(:error, "Those customers could not be merged.")}
    end
  end

  # The others in the group, one at a time, re-reading the survivor each time so
  # the next merge sees what the last one filled in.
  defp merge_all(scope, survivor, members) do
    members
    |> Enum.reject(&(&1.customer.id == survivor.id))
    |> Enum.reduce_while({:ok, survivor}, fn %{customer: loser}, {:ok, kept} ->
      kept = Repo.get!(Customer, kept.id)

      case Repo.get(Customer, loser.id) do
        nil ->
          {:cont, {:ok, kept}}

        loser ->
          case Sales.merge_customers(scope, kept, loser) do
            {:ok, kept} -> {:cont, {:ok, kept}}
            error -> {:halt, error}
          end
      end
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:customers}
      title="Possible duplicates"
      subtitle="Customers that share a mobile number"
      count={@count}
    >
      <:actions>
        <.button navigate={~p"/customers"} variant="ghost" size="sm">
          <.icon name="hero-arrow-left" /> All customers
        </.button>
      </:actions>

      <p class="mb-4 max-w-prose text-sm text-ink-2">
        Billing desks each keep their own customer records, so one person can end up
        recorded twice. Check each group: if the records are the same person, keep one —
        the others' invoices and receipts move to it, blank details are filled in from
        them, and every billing desk follows on its next sync.
        <span :if={!can?(@current_scope, :delete_records)}>Only the owner can merge.</span>
      </p>

      <div :if={@count > 0} id="duplicate-groups" class="flex flex-col gap-4">
        <section :for={group <- @groups} id={"group-#{group.mobile}"} class="card">
          <div class="card-head">
            <span class="flex items-center gap-2">
              <.icon name="hero-phone" class="size-4 text-ink-3" />
              <span class="tnum">{group.mobile}</span>
            </span>
            <span class="text-xs font-normal text-ink-3">
              {length(group.customers)} records
            </span>
          </div>
          <.table>
            <.table_header>
              <.table_row>
                <.table_head icon="hero-user">Name</.table_head>
                <.table_head icon="hero-identification">GSTIN</.table_head>
                <.table_head icon="hero-map-pin">Place of supply</.table_head>
                <.table_head icon="hero-computer-desktop">Recorded at</.table_head>
                <.table_head class="text-right">Invoices</.table_head>
                <.table_head class="text-right">Receipts</.table_head>
                <.table_head class="w-36"><span class="sr-only">Actions</span></.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row
                :for={%{customer: c, invoices: invoices, receipts: receipts} <- group.customers}
                id={"duplicate-#{c.id}"}
              >
                <.table_cell class="font-medium">
                  <.link navigate={~p"/customers/#{c}"} class="hover:underline">{c.name}</.link>
                </.table_cell>
                <.table_cell class="whitespace-nowrap">{c.gstin || "—"}</.table_cell>
                <.table_cell>{c.place_of_supply || "—"}</.table_cell>
                <.table_cell>
                  <.badge variant="secondary">{c.store_node_id}</.badge>
                </.table_cell>
                <.table_cell class="num">{invoices}</.table_cell>
                <.table_cell class="num">{receipts}</.table_cell>
                <.table_cell class="text-right">
                  <.button
                    :if={can?(@current_scope, :delete_records)}
                    id={"keep-#{c.id}"}
                    size="sm"
                    variant="outline"
                    phx-click="keep"
                    phx-value-id={c.id}
                    phx-value-mobile={group.mobile}
                    data-confirm={"Keep #{c.name} and merge the other #{length(group.customers) - 1} into it? Their invoices and receipts move to #{c.name}. This cannot be undone."}
                    data-confirm-ok="Merge"
                  >
                    Keep this one
                  </.button>
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </section>
      </div>

      <.empty_state
        :if={@count == 0}
        icon="hero-check-circle"
        title="No possible duplicates"
        message="No two customers share a mobile number."
      />
    </Layouts.app>
    """
  end
end
