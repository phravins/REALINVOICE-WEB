defmodule RealinvoiceCloudWeb.SettlementForm do
  @moduledoc """
  The shared form for money that settles documents: a customer receipt against
  invoices, or a vendor payment against bills. The two LiveViews differ only in
  where the open documents come from and where the record is saved.
  """
  use RealinvoiceCloudWeb, :html

  @doc """
  Fills allocations oldest-first until the amount (plus TDS) runs out — the
  usual way a payment is applied when nobody says otherwise.
  """
  def auto_allocate(open_items, available) do
    {allocations, _left} =
      Enum.map_reduce(open_items, available, fn {doc, owed}, left ->
        take = if Decimal.compare(left, owed) == :lt, do: Decimal.max(left, 0), else: owed
        {{doc.id, take}, Decimal.sub(left, take)}
      end)

    Map.new(allocations, fn {id, amount} ->
      {to_string(id), Decimal.to_string(amount, :normal)}
    end)
  end

  def parse_decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {d, ""} -> d
      _ -> Decimal.new(0)
    end
  end

  def parse_decimal(_), do: Decimal.new(0)

  attr :id, :string, required: true
  attr :party_label, :string, required: true
  attr :parties, :list, required: true
  attr :party_field, :string, required: true
  attr :form, :map, required: true
  attr :modes, :list, required: true
  attr :open_items, :list, required: true
  attr :allocations, :map, required: true
  attr :doc_label, :string, required: true
  attr :doc_number, :any, required: true
  attr :doc_date, :any, required: true
  attr :errors, :list, default: []
  attr :cancel_path, :string, required: true
  attr :submit_label, :string, required: true

  def settlement_form(assigns) do
    assigns =
      assigns
      |> assign(
        :allocated,
        assigns.allocations
        |> Map.values()
        |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, parse_decimal(&1)))
      )
      |> assign(
        :available,
        Decimal.add(
          parse_decimal(assigns.form["amount"]),
          parse_decimal(assigns.form["tds_amount"])
        )
      )

    ~H"""
    <form id={@id} phx-change="change" phx-submit="save" class="max-w-5xl space-y-8">
      <div
        :if={@errors != []}
        class="rounded-lg border border-destructive/30 bg-destructive/10 p-3 text-sm text-destructive"
      >
        <p :for={e <- @errors}>{e}</p>
      </div>
      
      <section class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <div class="space-y-1.5 sm:col-span-2 lg:col-span-1">
          <.label for={"#{@id}-party"}>{@party_label}</.label>
          
          <.select_input
            id={"#{@id}-party"}
            name={@party_field}
            value={@form[@party_field]}
            prompt={"Choose a #{String.downcase(@party_label)}"}
          >
            <option
              :for={p <- @parties}
              value={p.id}
              selected={@form[@party_field] == to_string(p.id)}
            >
              {p.name}
            </option>
          </.select_input>
        </div>
        
        <div class="space-y-1.5">
          <.label for={"#{@id}-date"}>Date</.label>
           <.input id={"#{@id}-date"} type="date" name="date" value={@form["date"]} />
        </div>
        
        <div class="space-y-1.5">
          <.label for={"#{@id}-mode"}>Mode</.label>
          
          <.select_input id={"#{@id}-mode"} name="mode" value={@form["mode"]}>
            <option :for={m <- @modes} value={m} selected={@form["mode"] == m}>{m}</option>
          </.select_input>
        </div>
        
        <div class="space-y-1.5">
          <.label for={"#{@id}-amount"}>Amount</.label>
          
          <.input
            id={"#{@id}-amount"}
            type="number"
            step="0.01"
            min="0"
            name="amount"
            value={@form["amount"]}
            class="text-right"
          />
        </div>
        
        <div class="space-y-1.5">
          <.label for={"#{@id}-tds"}>TDS deducted</.label>
          
          <.input
            id={"#{@id}-tds"}
            type="number"
            step="0.01"
            min="0"
            name="tds_amount"
            value={@form["tds_amount"]}
            class="text-right"
          />
        </div>
        
        <div class="space-y-1.5">
          <.label for={"#{@id}-reference"}>Reference (UTR / cheque no.)</.label>
          
          <.input id={"#{@id}-reference"} name="reference" value={@form["reference"]} maxlength="80" />
        </div>
      </section>
      
      <section>
        <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
          <.section_heading title={"Set against #{@doc_label}"} class="mb-0" />
          <.button :if={@open_items != []} type="button" size="sm" variant="outline" phx-click="auto">Apply oldest first</.button>
        </div>
        
        <p
          :if={@open_items == [] and @form[@party_field] not in [nil, ""]}
          class="text-sm text-muted-foreground"
        >
          Nothing is open for this {String.downcase(@party_label)}; the whole amount stays on account.
        </p>
        
        <.record_table :if={@open_items != []} id={"#{@id}-open"} rows={@open_items}>
          <:col :let={{doc, _owed}} label="Document">{@doc_number.(doc)}</:col>
          
          <:col :let={{doc, _owed}} label="Date">{date(@doc_date.(doc))}</:col>
          
          <:col :let={{_doc, owed}} label="Outstanding" align="right">{money(owed)}</:col>
          
          <:col :let={{doc, _owed}} label="Settle now" align="right">
            <.input
              type="number"
              step="0.01"
              min="0"
              name={"allocations[#{doc.id}]"}
              value={@allocations[to_string(doc.id)]}
              class="ml-auto h-8 w-32 text-right"
            />
          </:col>
        </.record_table>
        
        <p class="mt-3 text-sm tabular-nums">
          Allocated <span class="font-medium">{money(@allocated)}</span>
          of {money(@available)}
          <span :if={Decimal.gt?(@allocated, @available)} class="text-destructive"> — more than received</span>
          <span :if={Decimal.lt?(@allocated, @available)} class="text-muted-foreground"> · {money(
            Decimal.sub(@available, @allocated)
          )} stays on account</span>
        </p>
      </section>
      
      <section>
        <.label for={"#{@id}-notes"}>Notes</.label>
         <textarea
          id={"#{@id}-notes"}
          name="notes"
          rows="2"
          class="mt-1.5 w-full rounded-md border border-input bg-transparent px-3 py-2 text-sm"
        >{@form["notes"]}</textarea>
      </section>
      
      <div class="flex gap-2">
        <.button type="submit" phx-disable-with="Saving…">{@submit_label}</.button>
        <.link navigate={@cancel_path}><.button type="button" variant="ghost">Cancel</.button></.link>
      </div>
    </form>
    """
  end
end
