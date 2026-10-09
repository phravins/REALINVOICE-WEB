defmodule RealinvoiceCloudWeb.Sales.InvoiceLive.New do
  @moduledoc """
  Raising an invoice from the back office.

  Most invoices here were billed at a desk and synced up. This screen is for the
  ones that were not — an office sale, a correction billed centrally — so the
  document it writes is filed under the cloud desk rather than pretending to
  come from a till. `RealinvoiceCloud.Sales` explains why that matters.

  Every figure on the page is worked out by `RealinvoiceCloud.Gst.Tax` as
  you type, and again on save from the same lines, so what is stored is exactly
  what was on screen: per-line discount before tax, per-line tax rounding,
  CGST + SGST or IGST from the customer's place of supply, the total in words,
  and a due date from the payment terms.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_sales}}

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Catalogue
  alias RealinvoiceCloud.Gst.Tax

  @payment_types ~w(Cash Card UPI Credit)

  # {label, days}. "custom" means the user typed a due date themselves.
  @terms [
    {"Due on receipt", "0"},
    {"Net 7", "7"},
    {"Net 15", "15"},
    {"Net 30", "30"},
    {"Net 45", "45"},
    {"Net 60", "60"},
    {"Custom date", "custom"}
  ]

  @header_fields ~w(date customer_id payment_type terms due_date reference_no notes reverse_charge)

  # Number fields in the line table: the browser's spin buttons take a third of
  # a narrow input (clipping "18000.00" to "18000.0") and nobody steps a rate by
  # 0.01, so they are hidden and the padding tightened.
  @num_input "px-2 text-right tabular-nums [appearance:textfield] " <>
               "[&::-webkit-inner-spin-button]:appearance-none " <>
               "[&::-webkit-outer-spin-button]:appearance-none"

  @impl true
  def mount(params, _session, socket) do
    today = Date.to_iso8601(Date.utc_today())
    invoice = if params["id"], do: Sales.get_invoice!(params["id"])
    locked_lines? = invoice && (Sales.owned_by_desk?(invoice) or Sales.credited?(invoice))

    {:ok,
     socket
     |> assign(:page_title, if(invoice, do: "Edit #{invoice.invoice_no}", else: "New invoice"))
     |> assign(:invoice, invoice)
     |> assign(:locked_lines?, !!locked_lines?)
     |> assign(:payment_types, @payment_types)
     |> assign(:terms, @terms)
     |> assign(:num_input, @num_input)
     |> assign(:customers, Sales.list_customers())
     |> assign(:items, Catalogue.list_items())
     |> assign(:errors, [])
     |> assign(:form, %{
       "date" => today,
       "customer_id" => "",
       "payment_type" => "Cash",
       "terms" => "0",
       "due_date" => today,
       "reference_no" => "",
       "notes" => "",
       "reverse_charge" => "false"
     })
     |> assign(:lines, [blank_line()])
     |> load_existing_invoice(invoice)
     |> recalculate()}
  end

  defp load_existing_invoice(socket, nil), do: socket

  defp load_existing_invoice(socket, invoice) do
    lines =
      Enum.map(invoice.lines, fn line ->
        %{
          id: line.id,
          key: System.unique_integer([:positive]),
          item_id: to_string(line.item_id),
          qty: decimal_string(line.qty),
          rate: decimal_string(line.rate),
          tax_rate: percent_string(line.tax_rate),
          discount: decimal_string(line.discount),
          line_total: line.line_total
        }
      end)

    socket
    |> assign(:lines, lines)
    |> assign(:form, %{
      "date" => Date.to_iso8601(invoice.date),
      "customer_id" => to_string(invoice.customer_id || ""),
      "payment_type" => invoice.payment_type,
      "terms" => "custom",
      "due_date" => if(invoice.due_date, do: Date.to_iso8601(invoice.due_date), else: ""),
      "reference_no" => invoice.reference_no || "",
      "notes" => invoice.notes || "",
      "reverse_charge" => to_string(invoice.reverse_charge)
    })
  end

  defp blank_line do
    %{
      key: System.unique_integer([:positive]),
      item_id: "",
      qty: "1",
      rate: "",
      tax_rate: "",
      discount: "0"
    }
  end

  @impl true
  def handle_event(event, _params, %{assigns: %{locked_lines?: true}} = socket)
      when event in ["add_line", "remove_line"] do
    {:noreply, socket}
  end

  def handle_event("validate", params, socket) do
    {:noreply, update_form(socket, params)}
  end

  def handle_event("add_line", _params, socket) do
    {:noreply, socket |> assign(:lines, socket.assigns.lines ++ [blank_line()]) |> recalculate()}
  end

  def handle_event("remove_line", %{"key" => key}, socket) do
    key = String.to_integer(key)
    kept = Enum.reject(socket.assigns.lines, &(&1.key == key))
    kept = if kept == [], do: [blank_line()], else: kept
    {:noreply, socket |> assign(:lines, kept) |> recalculate()}
  end

  def handle_event("save", params, socket) do
    socket = update_form(socket, params)
    %{form: form, lines: lines} = socket.assigns

    attrs = %{
      date: form["date"],
      customer_id: blank_to_nil(form["customer_id"]),
      payment_type: form["payment_type"],
      due_date: form["due_date"],
      reference_no: form["reference_no"],
      notes: form["notes"],
      reverse_charge: form["reverse_charge"] == "true",
      lines: priced_lines(lines)
    }

    result =
      if socket.assigns.invoice,
        do: Sales.update_invoice(socket.assigns.current_scope, socket.assigns.invoice, attrs),
        else: Sales.create_manual_invoice(socket.assigns.current_scope, attrs)

    case result do
      {:ok, invoice} ->
        message =
          if socket.assigns.invoice,
            do: "Invoice updated.",
            else: "#{invoice.invoice_no} raised on the #{invoice.store_node_id} desk."

        {:noreply,
         socket |> put_flash(:info, message) |> push_navigate(to: ~p"/invoices/#{invoice}")}

      {:error, reason} when is_atom(reason) ->
        {:noreply, assign(socket, :errors, [refusal(reason)])}

      {:error, changeset} ->
        {:noreply, assign(socket, :errors, error_messages(changeset))}
    end
  end

  defp update_form(socket, params) do
    form =
      params
      |> Map.take(@header_fields)
      |> then(&Map.merge(socket.assigns.form, &1))
      |> apply_terms(socket.assigns.form)

    lines =
      if socket.assigns.locked_lines?,
        do: socket.assigns.lines,
        else: merge_lines(socket.assigns.lines, params["lines"], socket.assigns.items)

    socket
    |> assign(:form, form)
    |> assign(:lines, lines)
    |> recalculate()
  end

  # Terms drive the due date: change the terms or the invoice date and the due
  # date follows. Type a due date yourself and the terms become "Custom date",
  # so the two never quietly contradict each other.
  defp apply_terms(form, previous) do
    terms_changed? = form["terms"] != previous["terms"]
    date_changed? = form["date"] != previous["date"]
    due_changed? = form["due_date"] != previous["due_date"]

    cond do
      form["terms"] != "custom" and (terms_changed? or date_changed?) ->
        Map.put(form, "due_date", due_from_terms(form["date"], form["terms"]) || form["due_date"])

      due_changed? and form["due_date"] != due_from_terms(form["date"], form["terms"]) ->
        Map.put(form, "terms", "custom")

      true ->
        form
    end
  end

  defp due_from_terms(date, days) do
    with {:ok, date} <- Date.from_iso8601(date || ""),
         {days, ""} <- Integer.parse(days || "") do
      date |> Date.add(days) |> Date.to_iso8601()
    else
      _ -> nil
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

          base = %{
            line
            | qty: params["qty"] || line.qty,
              discount: params["discount"] || line.discount
          }

          if item_id != line.item_id do
            item = Enum.find(items, &(to_string(&1.id) == item_id))

            %{
              base
              | item_id: item_id,
                rate: (item && decimal_string(item.rate)) || "",
                tax_rate: (item && percent_string(item.tax_rate)) || ""
            }
          else
            %{
              base
              | rate: params["rate"] || line.rate,
                tax_rate: params["tax_rate"] || line.tax_rate
            }
          end
      end
    end)
  end

  defp line_item_hsn(_items, id) when id in [nil, ""], do: nil

  defp line_item_hsn(items, id) do
    case Enum.find(items, &(to_string(&1.id) == id)) do
      %{hsn_sac: hsn} -> hsn
      nil -> nil
    end
  end

  defp decimal_string(%Decimal{} = value), do: Decimal.to_string(value, :normal)

  # "18", not "18.00": a percentage reads better without trailing zeros, and it
  # fits the narrow column without clipping.
  defp percent_string(%Decimal{} = value),
    do: value |> Decimal.normalize() |> Decimal.to_string(:normal)

  # A row with no item chosen is a row the user has not filled in yet, not an
  # error to shout about — it simply does not count towards the totals.
  defp priced_lines(lines) do
    for line <- lines, line.item_id not in [nil, ""] do
      Map.take(line, [:id, :item_id, :qty, :rate, :tax_rate, :discount])
    end
  end

  defp recalculate(socket) do
    lines = priced_lines(socket.assigns.lines)
    customer = selected_customer(socket)
    place = customer && customer.place_of_supply

    totals =
      if socket.assigns.locked_lines? do
        socket.assigns.invoice
        |> Map.take([:subtotal, :cgst, :sgst, :igst, :round_off, :grand_total])
        |> Map.put(:discount_total, Decimal.new(0))
      else
        Tax.totals(lines, place)
      end

    socket
    |> assign(:customer, customer)
    |> assign(:intra_state?, Tax.intra_state?(place))
    |> assign(:totals, totals)
    |> assign(:billable?, lines != [])
  end

  defp selected_customer(socket) do
    case socket.assigns.form["customer_id"] do
      id when id in [nil, ""] -> nil
      id -> Enum.find(socket.assigns.customers, &(to_string(&1.id) == id))
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  # Turns a changeset into sentences a person can act on — including which line
  # a line error belongs to, rather than "Lines are invalid".
  defp error_messages(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _whole, key ->
        opts |> Keyword.get(String.to_existing_atom(key), "") |> to_string()
      end)
    end)
    |> Enum.flat_map(fn
      {:lines, per_line} when is_list(per_line) ->
        per_line
        |> Enum.with_index(1)
        |> Enum.flat_map(fn {errors, number} ->
          Enum.flat_map(errors, fn {field, messages} ->
            Enum.map(messages, &"Line #{number}: #{humanise(field)} #{&1}")
          end)
        end)

      {field, messages} when is_list(messages) ->
        Enum.map(messages, &"#{humanise(field)} #{&1}")

      {field, _nested} ->
        ["#{humanise(field)} are invalid"]
    end)
    |> Enum.uniq()
  end

  defp humanise(field) do
    field |> to_string() |> String.replace("_", " ") |> String.capitalize()
  end

  defp line_total(%{line_total: total}, true), do: total
  defp line_total(%{item_id: id}, _) when id in [nil, ""], do: nil
  defp line_total(line, _), do: Tax.price_line(line).line_total

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:invoices}
      title={@page_title}
      subtitle={
        if @invoice,
          do: "Invoice corrections",
          else: "Raised in the back office, filed under the #{Sales.cloud_desk()} desk"
      }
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
        Add one under <.link navigate={~p"/items/new"} class="underline">Items → New item</.link>,
        or wait for a billing desk to sync its catalogue.
      </.empty_state>
      
      <form
        :if={@items != []}
        id="invoice-form"
        phx-change="validate"
        phx-submit="save"
        class="grid gap-10 2xl:grid-cols-[minmax(0,1fr)_20rem]"
      >
        <div class="min-w-0 space-y-10">
          <p
            :if={@locked_lines?}
            id="invoice-edit-notice"
            class="border-y border-border py-3 text-sm text-muted-foreground"
          >
            You can edit the customer, dates, payment type, reference and notes.
            Line items and charged amounts are kept unchanged because this invoice
            was issued by a billing desk or has credit notes.
          </p>
          
          <div :if={@errors != []} class="border-y border-destructive/40 bg-destructive/5 px-4 py-3">
            <p class="text-sm font-medium text-destructive">This invoice was not saved</p>
            
            <ul class="mt-1 list-disc pl-5 text-xs text-destructive">
              <li :for={message <- @errors}>{message}</li>
            </ul>
          </div>
          
          <section>
            <.section_heading title="Invoice" />
            <div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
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
                <.label for="invoice-date">Invoice date</.label>
                 <.input id="invoice-date" type="date" name="date" value={@form["date"]} required />
              </div>
              
              <div class="space-y-1.5">
                <.label for="invoice-payment">Payment type</.label>
                
                <.select_input
                  id="invoice-payment"
                  name="payment_type"
                  value={@form["payment_type"]}
                >
                  <option
                    :if={@form["payment_type"] not in @payment_types}
                    value={@form["payment_type"]}
                    selected
                  >
                    {@form["payment_type"]}
                  </option>
                  
                  <option
                    :for={type <- @payment_types}
                    value={type}
                    selected={@form["payment_type"] == type}
                  >
                    {type}
                  </option>
                </.select_input>
              </div>
              
              <div class="space-y-1.5">
                <.label for="invoice-terms">Payment terms</.label>
                
                <.select_input id="invoice-terms" name="terms" value={@form["terms"]}>
                  <option
                    :for={{label, value} <- @terms}
                    value={value}
                    selected={@form["terms"] == value}
                  >
                    {label}
                  </option>
                </.select_input>
              </div>
              
              <div class="space-y-1.5">
                <.label for="invoice-due">Due date</.label>
                
                <.input
                  id="invoice-due"
                  type="date"
                  name="due_date"
                  value={@form["due_date"]}
                  min={@form["date"]}
                />
              </div>
              
              <div class="space-y-1.5">
                <.label for="invoice-reference">Reference / PO</.label>
                
                <.input
                  id="invoice-reference"
                  type="text"
                  name="reference_no"
                  value={@form["reference_no"]}
                  placeholder="PO-4471"
                  autocomplete="off"
                />
              </div>
              
              <div class="space-y-1.5">
                <span class="text-sm font-medium">Reverse charge</span>
                <label class="flex h-10 items-center gap-2 text-sm text-muted-foreground">
                  <input type="hidden" name="reverse_charge" value="false" />
                  <input
                    id="invoice-reverse-charge"
                    type="checkbox"
                    name="reverse_charge"
                    value="true"
                    checked={@form["reverse_charge"] == "true"}
                    class="size-4 rounded border-input accent-primary"
                  /> Recipient pays the tax (RCM)
                </label>
              </div>
            </div>
            
            <p id="tax-regime" class="mt-3 text-xs text-tertiary-foreground">
              <%= cond do %>
                <% @locked_lines? -> %>
                  Tax amounts remain as originally charged.
                <% is_nil(@customer) -> %>
                  A counter sale is billed where it stands, so CGST + SGST applies.
                <% @intra_state? -> %>
                  {@customer.name} is supplied in {@customer.place_of_supply || "the home state"}, so CGST + SGST applies.
                <% true -> %>
                  {@customer.name} is supplied in {@customer.place_of_supply}, outside the home state, so IGST applies.
              <% end %>
            </p>
          </section>
          
          <section>
            <.section_heading
              title="Line items"
              description={
                if @locked_lines?,
                  do: "Original line items and charged amounts",
                  else:
                    "Rate and tax come from the catalogue when you pick an item and stay editable. A discount comes off the line before tax."
              }
            />
            <div class="overflow-x-auto">
              <.table class="min-w-[46rem]">
                <.table_header>
                  <.table_row>
                    <.table_head class="font-normal text-tertiary-foreground">Item</.table_head>
                    
                    <.table_head class="w-20 text-right font-normal text-tertiary-foreground">
                      Qty
                    </.table_head>
                    
                    <.table_head class="w-32 text-right font-normal text-tertiary-foreground">
                      Rate
                    </.table_head>
                    
                    <.table_head class="w-20 text-right font-normal text-tertiary-foreground">
                      Disc %
                    </.table_head>
                    
                    <.table_head class="w-24 text-right font-normal text-tertiary-foreground">
                      Tax %
                    </.table_head>
                    
                    <.table_head class="w-32 text-right font-normal text-tertiary-foreground">
                      Line total
                    </.table_head>
                    
                    <.table_head class="w-10"><span class="sr-only">Remove</span></.table_head>
                  </.table_row>
                </.table_header>
                
                <.table_body>
                  <.table_row
                    :for={{line, index} <- Enum.with_index(@lines)}
                    id={"line-#{line.key}"}
                  >
                    <.table_cell class="min-w-56">
                      <.select_input
                        id={"line-#{line.key}-item"}
                        name={"lines[#{index}][item_id]"}
                        value={line.item_id}
                        prompt="Choose an item"
                        disabled={@locked_lines?}
                      >
                        <option
                          :for={item <- @items}
                          value={item.id}
                          selected={line.item_id == to_string(item.id)}
                        >
                          {item.description || item.item_code}
                        </option>
                      </.select_input>
                      
                      <p
                        :if={line_item_hsn(@items, line.item_id)}
                        class="mt-1 text-xs text-tertiary-foreground tabular-nums"
                      >
                        HSN/SAC {line_item_hsn(@items, line.item_id)}
                      </p>
                      
                      <p
                        :if={line.item_id not in [nil, ""] && !line_item_hsn(@items, line.item_id)}
                        class="mt-1 text-xs text-destructive"
                      >
                        No HSN/SAC on this item — add one in Items before issuing.
                      </p>
                    </.table_cell>
                    
                    <.table_cell>
                      <.input
                        id={"line-#{line.key}-qty"}
                        type="number"
                        name={"lines[#{index}][qty]"}
                        value={line.qty}
                        step="any"
                        min="0"
                        class={@num_input}
                        disabled={@locked_lines?}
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
                        class={@num_input}
                        disabled={@locked_lines?}
                      />
                    </.table_cell>
                    
                    <.table_cell>
                      <.input
                        id={"line-#{line.key}-discount"}
                        type="number"
                        name={"lines[#{index}][discount]"}
                        value={line.discount}
                        step="any"
                        min="0"
                        max="100"
                        class={@num_input}
                        disabled={@locked_lines?}
                      />
                    </.table_cell>
                    
                    <.table_cell>
                      <.input
                        id={"line-#{line.key}-tax"}
                        type="number"
                        name={"lines[#{index}][tax_rate]"}
                        value={line.tax_rate}
                        step="any"
                        min="0"
                        max="100"
                        class={@num_input}
                        disabled={@locked_lines?}
                      />
                    </.table_cell>
                    
                    <.table_cell class="text-right whitespace-nowrap">
                      {money(line_total(line, @locked_lines?))}
                    </.table_cell>
                    
                    <.table_cell>
                      <.button
                        :if={!@locked_lines?}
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
              :if={!@locked_lines?}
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
            <.section_heading
              title="Notes"
              description="Printed on the invoice — terms, bank details, a thank-you."
            /> <textarea
              id="invoice-notes"
              name="notes"
              rows="3"
              maxlength="2000"
              placeholder="Payment by NEFT to …"
              class="w-full rounded-md border border-input bg-transparent px-3 py-2 text-sm shadow-xs outline-none placeholder:text-muted-foreground focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/50"
            >{@form["notes"]}</textarea>
          </section>
        </div>
        
        <aside class="max-w-md 2xl:sticky 2xl:top-24 2xl:max-w-none 2xl:self-start">
          <.section_heading title="Summary" />
          <dl
            id="invoice-summary"
            class="divide-y divide-border border-y border-border tabular-nums"
          >
            <div
              :if={Decimal.gt?(@totals.discount_total, 0)}
              class="flex items-baseline justify-between gap-6 py-3"
            >
              <dt class="text-sm text-muted-foreground">Discount</dt>
              
              <dd id="discount-total" class="text-sm">−{money(@totals.discount_total)}</dd>
            </div>
            
            <div class="flex items-baseline justify-between gap-6 py-3">
              <dt class="text-sm text-muted-foreground">Taxable value</dt>
              
              <dd id="taxable-value" class="text-sm">{money(@totals.subtotal)}</dd>
            </div>
            
            <div
              :if={Decimal.gt?(@totals.cgst, 0)}
              class="flex items-baseline justify-between gap-6 py-3"
            >
              <dt class="text-sm text-muted-foreground">CGST</dt>
              
              <dd id="cgst" class="text-sm">{money(@totals.cgst)}</dd>
            </div>
            
            <div
              :if={Decimal.gt?(@totals.sgst, 0)}
              class="flex items-baseline justify-between gap-6 py-3"
            >
              <dt class="text-sm text-muted-foreground">SGST</dt>
              
              <dd id="sgst" class="text-sm">{money(@totals.sgst)}</dd>
            </div>
            
            <div
              :if={Decimal.gt?(@totals.igst, 0)}
              class="flex items-baseline justify-between gap-6 py-3"
            >
              <dt class="text-sm text-muted-foreground">IGST</dt>
              
              <dd id="igst" class="text-sm">{money(@totals.igst)}</dd>
            </div>
            
            <div
              :if={@totals[:round_off] && !Decimal.eq?(@totals.round_off, 0)}
              class="flex items-baseline justify-between gap-6 py-3"
            >
              <dt class="text-sm text-muted-foreground">Round off</dt>
              
              <dd id="round-off" class="text-sm">
                {if Decimal.negative?(@totals.round_off), do: "−", else: "+"}{money(
                  Decimal.abs(@totals.round_off)
                )}
              </dd>
            </div>
            
            <div class="flex items-baseline justify-between gap-6 py-3">
              <dt class="text-sm font-medium">Grand total</dt>
              
              <dd id="grand-total" class="text-base font-semibold">{money(@totals.grand_total)}</dd>
            </div>
          </dl>
          
          <p id="amount-in-words" class="mt-3 text-xs leading-relaxed text-muted-foreground">
            {amount_in_words(@totals.grand_total)}
          </p>
          
          <p
            :if={@form["due_date"] not in [nil, ""]}
            id="due-summary"
            class="mt-3 text-xs text-tertiary-foreground"
          >
            Due {due_label(@form["due_date"])}
          </p>
          
          <div class="mt-6 flex flex-col gap-2">
            <.button id="save-invoice" disabled={!@billable?} phx-disable-with="Saving…">
              {if @invoice, do: "Save changes", else: "Raise invoice"}
            </.button>
            
            <.link navigate={~p"/invoices"}>
              <.button type="button" variant="ghost" class="w-full">Cancel</.button>
            </.link>
            
            <p :if={!@billable?} class="text-xs text-tertiary-foreground">
              Choose an item on at least one line.
            </p>
          </div>
        </aside>
      </form>
    </Layouts.app>
    """
  end

  defp due_label(iso) do
    case Date.from_iso8601(iso) do
      {:ok, date} -> date(date)
      _ -> iso
    end
  end
end
