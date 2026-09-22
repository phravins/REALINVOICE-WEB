defmodule RealinvoiceCloudWeb.InvoiceLive.New do
  @moduledoc """
  Raising an invoice from the back office.

  Most invoices here were billed at a desk and synced up. This screen is for the
  ones that were not — an office sale, a correction billed centrally — so the
  document it writes is filed under the cloud desk rather than pretending to
  come from a till. `RealinvoiceCloud.Billing` explains why that matters.

  The totals are computed as you type by `RealinvoiceCloud.Billing.Gst` and
  again on save, from the same lines, so what is stored is what was on screen.
  """
  use RealinvoiceCloudWeb, :live_view

  alias RealinvoiceCloud.Billing
  alias RealinvoiceCloud.Billing.Gst

  @payment_types ~w(Cash Card UPI Credit)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "New invoice")
     |> assign(:payment_types, @payment_types)
     |> assign(:customers, Billing.list_customers())
     |> assign(:items, Billing.list_items())
     |> assign(:errors, [])
     |> assign(:form, %{
       "date" => Date.to_iso8601(Date.utc_today()),
       "customer_id" => "",
       "payment_type" => "Cash"
     })
     |> assign(:lines, [blank_line()])
     |> recalculate()}
  end

  defp blank_line do
    %{key: System.unique_integer([:positive]), item_id: "", qty: "1", rate: "", tax_rate: ""}
  end

  @impl true
  def handle_event("validate", params, socket) do
    {:noreply,
     socket
     |> assign(:form, Map.take(params, ~w(date customer_id payment_type)))
     |> assign(:lines, merge_lines(socket.assigns.lines, params["lines"], socket.assigns.items))
     |> recalculate()}
  end

  def handle_event("add_line", _params, socket) do
    {:noreply, socket |> assign(:lines, socket.assigns.lines ++ [blank_line()]) |> recalculate()}
  end

  def handle_event("remove_line", %{"key" => key}, socket) do
    key = String.to_integer(key)
    kept = Enum.reject(socket.assigns.lines, &(&1.key == key))

    # Never leave the form with nothing to fill in.
    kept = if kept == [], do: [blank_line()], else: kept

    {:noreply, socket |> assign(:lines, kept) |> recalculate()}
  end

  def handle_event("save", _params, socket) do
    %{form: form, lines: lines} = socket.assigns

    attrs = %{
      date: form["date"],
      customer_id: blank_to_nil(form["customer_id"]),
      payment_type: form["payment_type"],
      created_by: created_by(socket.assigns.current_scope),
      lines: Enum.map(priced_lines(lines), &Map.take(&1, [:item_id, :qty, :rate, :tax_rate]))
    }

    case Billing.create_manual_invoice(attrs) do
      {:ok, invoice} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{invoice.invoice_no} raised on the #{invoice.store_node_id} desk.")
         |> push_navigate(to: ~p"/invoices/#{invoice}")}

      {:error, changeset} ->
        {:noreply, assign(socket, :errors, error_messages(changeset))}
    end
  end

  # Keeps the rows the user is editing, and refills rate and tax from the
  # catalogue whenever the item on a row changes — picking a product is how you
  # price a line. Both stay editable afterwards: the line records what was
  # actually charged, not what the catalogue says today.
  defp merge_lines(lines, nil, _items), do: lines

  defp merge_lines(lines, submitted, items) do
    lines
    |> Enum.with_index()
    |> Enum.map(fn {line, index} ->
      case Map.get(submitted, to_string(index)) do
        nil ->
          line

        params ->
          item_id = params["item_id"] || ""

          if item_id != line.item_id do
            item = Enum.find(items, &(to_string(&1.id) == item_id))

            %{
              line
              | item_id: item_id,
                qty: params["qty"] || line.qty,
                rate: (item && to_string(item.rate)) || "",
                tax_rate: (item && to_string(item.tax_rate)) || ""
            }
          else
            %{
              line
              | item_id: item_id,
                qty: params["qty"] || line.qty,
                rate: params["rate"] || line.rate,
                tax_rate: params["tax_rate"] || line.tax_rate
            }
          end
      end
    end)
  end

  # A row with no item chosen is a row the user has not filled in yet, not an
  # error to shout about — it simply does not count towards the totals.
  defp priced_lines(lines) do
    for line <- lines, line.item_id not in [nil, ""] do
      %{
        item_id: line.item_id,
        qty: line.qty,
        rate: line.rate,
        tax_rate: line.tax_rate
      }
    end
  end

  defp recalculate(socket) do
    lines = priced_lines(socket.assigns.lines)
    customer = selected_customer(socket)

    socket
    |> assign(:customer, customer)
    |> assign(:totals, Gst.totals(lines, customer && customer.place_of_supply))
    |> assign(:billable?, lines != [])
  end

  defp selected_customer(socket) do
    case socket.assigns.form["customer_id"] do
      id when id in [nil, ""] -> nil
      id -> Enum.find(socket.assigns.customers, &(to_string(&1.id) == id))
    end
  end

  defp created_by(%{user: %{email: email}}), do: email
  defp created_by(_scope), do: nil

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp error_messages(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _whole, key ->
        opts |> Keyword.get(String.to_existing_atom(key), "") |> to_string()
      end)
    end)
    |> Enum.flat_map(fn
      {field, messages} when is_list(messages) ->
        Enum.map(messages, &"#{humanise(field)} #{&1}")

      {field, nested} when is_map(nested) ->
        [{field, nested}] |> Enum.map(fn {f, _} -> "#{humanise(f)} are invalid" end)

      {field, nested} when is_list(nested) ->
        ["#{humanise(field)} are invalid"]
    end)
    |> Enum.uniq()
  end

  defp humanise(field) do
    field |> to_string() |> String.replace("_", " ") |> String.capitalize()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:invoices}
      title="New invoice"
      subtitle={"Raised in the back office, filed under the #{Billing.cloud_desk()} desk"}
    >
      <:actions>
        <.link navigate={~p"/invoices"}>
          <.button variant="ghost" size="sm">
            <.icon name="hero-arrow-left" class="mr-1.5 size-4" /> All invoices
          </.button>
        </.link>
      </:actions>

      <.empty_state
        :if={@items == []}
        icon="hero-cube"
        title="No items to bill"
        message="An invoice needs something on it, and the catalogue is empty."
      >
        Items arrive from your billing desks as they sync. Once one has, its
        products can be billed here.
      </.empty_state>

      <form
        :if={@items != []}
        id="invoice-form"
        phx-change="validate"
        phx-submit="save"
        class="max-w-4xl space-y-10"
      >
        <div :if={@errors != []} class="border-y border-destructive/40 bg-destructive/5 px-4 py-3">
          <p class="text-sm font-medium text-destructive">This invoice was not saved</p>
          <ul class="mt-1 list-disc pl-5 text-xs text-destructive">
            <li :for={message <- @errors}>{message}</li>
          </ul>
        </div>

        <section>
          <.section_heading title="Invoice" />

          <div class="grid gap-4 sm:grid-cols-3">
            <div class="space-y-1.5">
              <.label for="invoice-date">Date</.label>
              <.input id="invoice-date" type="date" name="date" value={@form["date"]} required />
            </div>

            <div class="space-y-1.5">
              <.label for="invoice-customer">Customer</.label>
              <.select_input
                id="invoice-customer"
                name="customer_id"
                value={@form["customer_id"]}
                prompt="Counter sale"
              >
                <option
                  :for={customer <- @customers}
                  value={customer.id}
                  selected={@form["customer_id"] == to_string(customer.id)}
                >
                  {customer.name}
                </option>
              </.select_input>
            </div>

            <div class="space-y-1.5">
              <.label for="invoice-payment">Payment type</.label>
              <.select_input id="invoice-payment" name="payment_type" value={@form["payment_type"]}>
                <option
                  :for={type <- @payment_types}
                  value={type}
                  selected={@form["payment_type"] == type}
                >
                  {type}
                </option>
              </.select_input>
            </div>
          </div>

          <p class="mt-3 text-xs text-tertiary-foreground">
            <%= if @customer do %>
              {@customer.name} is billed in {@customer.place_of_supply || "no recorded state"} — {if Gst.intra_state?(
                                                                                                       @customer.place_of_supply
                                                                                                     ),
                                                                                                     do:
                                                                                                       "CGST + SGST",
                                                                                                     else:
                                                                                                       "IGST"} applies.
            <% else %>
              A counter sale is billed where it stands, so CGST + SGST applies.
            <% end %>
          </p>
        </section>

        <section>
          <.section_heading
            title="Line items"
            description="Rate and tax are filled in from the catalogue when you pick an item, and stay editable — a line records what was actually charged."
          />

          <div class="overflow-x-auto">
            <.table>
              <.table_header>
                <.table_row>
                  <.table_head class="font-normal text-tertiary-foreground">Item</.table_head>
                  <.table_head class="w-24 text-right font-normal text-tertiary-foreground">
                    Qty
                  </.table_head>
                  <.table_head class="w-32 text-right font-normal text-tertiary-foreground">
                    Rate
                  </.table_head>
                  <.table_head class="w-28 text-right font-normal text-tertiary-foreground">
                    Tax %
                  </.table_head>
                  <.table_head class="w-32 text-right font-normal text-tertiary-foreground">
                    Line total
                  </.table_head>
                  <.table_head class="w-10"><span class="sr-only">Remove</span></.table_head>
                </.table_row>
              </.table_header>
              <.table_body>
                <.table_row :for={{line, index} <- Enum.with_index(@lines)} id={"line-#{line.key}"}>
                  <.table_cell>
                    <.select_input
                      id={"line-#{line.key}-item"}
                      name={"lines[#{index}][item_id]"}
                      value={line.item_id}
                      prompt="Choose an item"
                    >
                      <option
                        :for={item <- @items}
                        value={item.id}
                        selected={line.item_id == to_string(item.id)}
                      >
                        {item.description || item.item_code}
                      </option>
                    </.select_input>
                  </.table_cell>
                  <.table_cell>
                    <.input
                      id={"line-#{line.key}-qty"}
                      type="number"
                      name={"lines[#{index}][qty]"}
                      value={line.qty}
                      step="0.001"
                      min="0"
                      class="text-right"
                    />
                  </.table_cell>
                  <.table_cell>
                    <.input
                      id={"line-#{line.key}-rate"}
                      type="number"
                      name={"lines[#{index}][rate]"}
                      value={line.rate}
                      step="0.01"
                      min="0"
                      class="text-right"
                    />
                  </.table_cell>
                  <.table_cell>
                    <.input
                      id={"line-#{line.key}-tax"}
                      type="number"
                      name={"lines[#{index}][tax_rate]"}
                      value={line.tax_rate}
                      step="0.01"
                      min="0"
                      max="100"
                      class="text-right"
                    />
                  </.table_cell>
                  <.table_cell class="text-right whitespace-nowrap">
                    {money(line_total(line))}
                  </.table_cell>
                  <.table_cell>
                    <.button
                      type="button"
                      variant="ghost"
                      size="sm"
                      phx-click="remove_line"
                      phx-value-key={line.key}
                      aria-label="Remove line"
                    >
                      <.icon name="hero-x-mark" class="size-4" />
                    </.button>
                  </.table_cell>
                </.table_row>
              </.table_body>
            </.table>
          </div>

          <.button
            id="add-line"
            type="button"
            variant="ghost"
            size="sm"
            phx-click="add_line"
            class="mt-3"
          >
            <.icon name="hero-plus" class="mr-1.5 size-4" /> Add line
          </.button>
        </section>

        <section>
          <.section_heading title="Summary" />

          <dl class="ml-auto max-w-sm divide-y divide-border border-y border-border tabular-nums">
            <div class="flex items-baseline justify-between gap-6 py-3">
              <dt class="text-sm text-muted-foreground">Taxable value</dt>
              <dd class="text-sm">{money(@totals.subtotal)}</dd>
            </div>
            <div
              :if={Decimal.gt?(@totals.cgst, 0)}
              class="flex items-baseline justify-between gap-6 py-3"
            >
              <dt class="text-sm text-muted-foreground">CGST</dt>
              <dd class="text-sm">{money(@totals.cgst)}</dd>
            </div>
            <div
              :if={Decimal.gt?(@totals.sgst, 0)}
              class="flex items-baseline justify-between gap-6 py-3"
            >
              <dt class="text-sm text-muted-foreground">SGST</dt>
              <dd class="text-sm">{money(@totals.sgst)}</dd>
            </div>
            <div
              :if={Decimal.gt?(@totals.igst, 0)}
              class="flex items-baseline justify-between gap-6 py-3"
            >
              <dt class="text-sm text-muted-foreground">IGST</dt>
              <dd class="text-sm">{money(@totals.igst)}</dd>
            </div>
            <div class="flex items-baseline justify-between gap-6 py-3">
              <dt class="text-sm font-medium">Grand total</dt>
              <dd id="grand-total" class="text-base font-semibold">{money(@totals.grand_total)}</dd>
            </div>
          </dl>
        </section>

        <div class="flex items-center gap-3">
          <.button id="save-invoice" disabled={!@billable?} phx-disable-with="Saving…">
            Raise invoice
          </.button>
          <.link navigate={~p"/invoices"}>
            <.button type="button" variant="ghost">Cancel</.button>
          </.link>
          <p :if={!@billable?} class="text-xs text-tertiary-foreground">
            Choose an item on at least one line.
          </p>
        </div>
      </form>
    </Layouts.app>
    """
  end

  defp line_total(%{item_id: id}) when id in [nil, ""], do: nil
  defp line_total(line), do: Gst.price_line(line).line_total
end
