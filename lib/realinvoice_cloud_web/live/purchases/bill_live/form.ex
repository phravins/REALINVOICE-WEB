defmodule RealinvoiceCloudWeb.Purchases.BillLive.Form do
  @moduledoc """
  Recording a vendor's bill, or correcting one nothing has been paid against.

  Lines are priced with the same arithmetic as sales; picking a category fills
  in its usual GST rate. The vendor's state against the business's own decides
  CGST + SGST or IGST, and the totals update as you type.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_purchases}}

  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Gst.Tax
  alias RealinvoiceCloud.Purchases

  @header ~w(vendor_id bill_no bill_date due_date reverse_charge itc_eligible notes)

  @impl true
  def mount(params, _session, socket) do
    bill = if id = params["id"], do: Purchases.get_bill!(id)

    {:ok,
     socket
     |> assign(
       :page_title,
       if(bill, do: "Edit #{bill.reference}", else: "Record a purchase bill")
     )
     |> assign(:bill, bill)
     |> assign(
       :vendors,
       Purchases.list_vendors() |> Enum.filter(&(&1.active or (bill && &1.id == bill.vendor_id)))
     )
     |> assign(:categories, Purchases.list_categories(active_only: true))
     |> assign(:errors, [])
     |> assign_initial(bill)
     |> recalculate()}
  end

  defp assign_initial(socket, nil) do
    socket
    |> assign(:form, %{
      "vendor_id" => "",
      "bill_no" => "",
      "bill_date" => Date.to_iso8601(Date.utc_today()),
      "due_date" => "",
      "reverse_charge" => "false",
      "itc_eligible" => "true",
      "notes" => ""
    })
    |> assign(:lines, [blank_line()])
  end

  defp assign_initial(socket, bill) do
    socket
    |> assign(:form, %{
      "vendor_id" => to_string(bill.vendor_id),
      "bill_no" => bill.bill_no,
      "bill_date" => Date.to_iso8601(bill.bill_date),
      "due_date" => (bill.due_date && Date.to_iso8601(bill.due_date)) || "",
      "reverse_charge" => to_string(bill.reverse_charge),
      "itc_eligible" => to_string(bill.itc_eligible),
      "notes" => bill.notes || ""
    })
    |> assign(
      :lines,
      Enum.map(bill.lines, fn line ->
        %{
          "key" => System.unique_integer([:positive]),
          "id" => line.id,
          "category_id" => to_string(line.category_id),
          "description" => line.description,
          "hsn_sac" => line.hsn_sac || "",
          "qty" => Decimal.to_string(line.qty, :normal),
          "rate" => Decimal.to_string(line.rate, :normal),
          "tax_rate" => line.tax_rate |> Decimal.normalize() |> Decimal.to_string(:normal)
        }
      end)
    )
  end

  defp blank_line do
    %{
      "key" => System.unique_integer([:positive]),
      "category_id" => "",
      "description" => "",
      "hsn_sac" => "",
      "qty" => "1",
      "rate" => "",
      "tax_rate" => ""
    }
  end

  @impl true
  def handle_event("change", params, socket) do
    {:noreply, socket |> merge_params(params) |> recalculate()}
  end

  def handle_event("add_line", _params, socket) do
    {:noreply, socket |> assign(:lines, socket.assigns.lines ++ [blank_line()]) |> recalculate()}
  end

  def handle_event("remove_line", %{"key" => key}, socket) do
    lines = Enum.reject(socket.assigns.lines, &(to_string(&1["key"]) == key))

    {:noreply,
     socket |> assign(:lines, if(lines == [], do: [blank_line()], else: lines)) |> recalculate()}
  end

  def handle_event("save", params, socket) do
    socket = merge_params(socket, params)

    attrs =
      Map.put(
        socket.assigns.form,
        "lines",
        Enum.map(socket.assigns.lines, &Map.delete(&1, "key"))
      )

    scope = socket.assigns.current_scope

    result =
      if socket.assigns.bill,
        do: Purchases.update_bill(scope, socket.assigns.bill, attrs),
        else: Purchases.create_bill(scope, attrs)

    case result do
      {:ok, bill} ->
        {:noreply,
         socket
         |> put_flash(:info, "Bill #{bill.bill_no} saved as #{bill.reference}.")
         |> push_navigate(to: ~p"/bills/#{bill}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :errors, errors(changeset))}

      {:error, reason} ->
        {:noreply, assign(socket, :errors, [refusal(reason)])}
    end
  end

  defp merge_params(socket, params) do
    form = Map.merge(socket.assigns.form, Map.take(params, @header))
    submitted = params["lines"] || %{}

    lines =
      socket.assigns.lines
      |> Enum.with_index()
      |> Enum.map(fn {line, index} ->
        case Map.get(submitted, to_string(index)) do
          nil ->
            line

          new ->
            merged =
              Map.merge(
                line,
                Map.take(new, ~w(category_id description hsn_sac qty rate tax_rate))
              )

            if new["category_id"] != line["category_id"] and new["category_id"] not in [nil, ""] do
              category =
                Enum.find(socket.assigns.categories, &(to_string(&1.id) == new["category_id"]))

              merged
              |> Map.put(
                "tax_rate",
                category &&
                  category.default_tax_rate |> Decimal.normalize() |> Decimal.to_string(:normal)
              )
              |> then(
                &if(&1["description"] in [nil, ""] and category,
                  do: Map.put(&1, "description", category.name),
                  else: &1
                )
              )
            else
              merged
            end
        end
      end)

    socket |> assign(:form, form) |> assign(:lines, lines)
  end

  defp recalculate(socket) do
    vendor =
      Enum.find(socket.assigns.vendors, &(to_string(&1.id) == socket.assigns.form["vendor_id"]))

    priced = Enum.filter(socket.assigns.lines, &(&1["rate"] not in [nil, ""]))

    socket
    |> assign(:vendor, vendor)
    |> assign(:intra?, Tax.intra_state?(vendor && vendor.state))
    |> assign(:totals, Tax.totals(priced, vendor && vendor.state))
  end

  defp errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), "") |> to_string()
      end)
    end)
    |> Enum.flat_map(fn
      {:lines, per_line} when is_list(per_line) ->
        per_line
        |> Enum.with_index(1)
        |> Enum.flat_map(fn {errs, n} ->
          Enum.flat_map(errs, fn {field, msgs} ->
            Enum.map(msgs, &"Line #{n}: #{humanize(field)} #{&1}")
          end)
        end)

      {field, msgs} when is_list(msgs) ->
        Enum.map(msgs, &"#{humanize(field)} #{&1}")

      _ ->
        []
    end)
  end

  defp humanize(field),
    do: field |> to_string() |> String.replace("_", " ") |> String.capitalize()

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:bills}
      title={@page_title}
      subtitle="Copy the figures from the vendor's bill"
    >
      <form
        id="bill-form"
        phx-change="change"
        phx-submit="save"
        class="grid gap-8 2xl:grid-cols-[minmax(0,1fr)_20rem]"
      >
        <div class="min-w-0 space-y-8">
          <div
            :if={@errors != []}
            id="bill-errors"
            class="rounded-lg border border-destructive/30 bg-destructive/10 p-3 text-sm text-destructive"
          >
            <p :for={error <- @errors}>{error}</p>
          </div>
          
          <section class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            <div class="space-y-1.5 sm:col-span-2 lg:col-span-1">
              <.label for="bill-vendor">Vendor</.label>
              
              <.select_input
                id="bill-vendor"
                name="vendor_id"
                value={@form["vendor_id"]}
                prompt="Choose a vendor"
              >
                <option
                  :for={v <- @vendors}
                  value={v.id}
                  selected={@form["vendor_id"] == to_string(v.id)}
                >
                  {v.name}{if v.gstin, do: " · #{v.gstin}"}
                </option>
              </.select_input>
              
              <p :if={@vendors == []} class="text-xs text-tertiary-foreground">
                <.link navigate={~p"/vendors/new"} class="underline">Add a vendor</.link> first.
              </p>
            </div>
            
            <div class="space-y-1.5">
              <.label for="bill-no">Vendor's bill number</.label>
              
              <.input
                id="bill-no"
                name="bill_no"
                value={@form["bill_no"]}
                maxlength="40"
                autocomplete="off"
              />
            </div>
            
            <div class="space-y-1.5">
              <.label for="bill-date">Bill date</.label>
               <.input id="bill-date" type="date" name="bill_date" value={@form["bill_date"]} />
            </div>
            
            <div class="space-y-1.5">
              <.label for="bill-due">Due date</.label>
              
              <.input
                id="bill-due"
                type="date"
                name="due_date"
                value={@form["due_date"]}
                min={@form["bill_date"]}
              />
            </div>
            
            <div class="space-y-2 pt-6 text-sm">
              <label class="flex items-center gap-2">
                <input type="hidden" name="itc_eligible" value="false" />
                <input
                  type="checkbox"
                  name="itc_eligible"
                  value="true"
                  checked={@form["itc_eligible"] == "true"}
                  class="size-4 accent-primary"
                /> Input tax credit can be claimed
              </label>
              
              <label class="flex items-center gap-2">
                <input type="hidden" name="reverse_charge" value="false" />
                <input
                  type="checkbox"
                  name="reverse_charge"
                  value="true"
                  checked={@form["reverse_charge"] == "true"}
                  class="size-4 accent-primary"
                /> Reverse charge (we pay the GST)
              </label>
            </div>
          </section>
          
          <section>
            <.section_heading title="Lines" />
            <div class="overflow-x-auto">
              <table class="w-full text-sm">
                <thead class="text-left text-xs text-tertiary-foreground">
                  <tr>
                    <th class="py-1.5 pr-2 font-normal">Category</th>
                    
                    <th class="py-1.5 pr-2 font-normal">Description</th>
                    
                    <th class="py-1.5 pr-2 font-normal">HSN/SAC</th>
                    
                    <th class="w-20 py-1.5 pr-2 text-right font-normal">Qty</th>
                    
                    <th class="w-28 py-1.5 pr-2 text-right font-normal">Rate</th>
                    
                    <th class="w-20 py-1.5 pr-2 text-right font-normal">GST %</th>
                    
                    <th class="w-8"></th>
                  </tr>
                </thead>
                
                <tbody>
                  <tr
                    :for={{line, i} <- Enum.with_index(@lines)}
                    id={"bill-line-#{line["key"]}"}
                    class="align-top"
                  >
                    <td class="py-1 pr-2">
                      <.select_input
                        id={"line-#{line["key"]}-category"}
                        name={"lines[#{i}][category_id]"}
                        value={line["category_id"]}
                        prompt="Choose"
                        class="h-9 min-w-40"
                      >
                        <option
                          :for={c <- @categories}
                          value={c.id}
                          selected={line["category_id"] == to_string(c.id)}
                        >
                          {c.name}
                        </option>
                      </.select_input>
                    </td>
                    
                    <td class="py-1 pr-2">
                      <.input
                        name={"lines[#{i}][description]"}
                        value={line["description"]}
                        class="h-9 min-w-40"
                      />
                    </td>
                    
                    <td class="py-1 pr-2">
                      <.input
                        name={"lines[#{i}][hsn_sac]"}
                        value={line["hsn_sac"]}
                        maxlength="8"
                        class="h-9 w-24"
                      />
                    </td>
                    
                    <td class="py-1 pr-2">
                      <.input
                        type="number"
                        step="any"
                        min="0"
                        name={"lines[#{i}][qty]"}
                        value={line["qty"]}
                        class="h-9 text-right"
                      />
                    </td>
                    
                    <td class="py-1 pr-2">
                      <.input
                        type="number"
                        step="0.01"
                        min="0"
                        name={"lines[#{i}][rate]"}
                        value={line["rate"]}
                        class="h-9 text-right"
                      />
                    </td>
                    
                    <td class="py-1 pr-2">
                      <.input
                        type="number"
                        step="0.01"
                        min="0"
                        max="100"
                        name={"lines[#{i}][tax_rate]"}
                        value={line["tax_rate"]}
                        class="h-9 text-right"
                      />
                    </td>
                    
                    <td class="py-1">
                      <button
                        type="button"
                        phx-click="remove_line"
                        phx-value-key={line["key"]}
                        class="inline-flex size-8 items-center justify-center rounded-md text-muted-foreground hover:bg-destructive/10 hover:text-destructive"
                        aria-label="Remove line"
                      >
                        <.icon name="hero-x-mark" class="size-4" />
                      </button>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
            
            <.button type="button" variant="outline" size="sm" phx-click="add_line" class="mt-3">
              <.icon name="hero-plus" class="mr-1.5 size-4" /> Add line
            </.button>
          </section>
          
          <section>
            <.label for="bill-notes">Notes</.label>
             <textarea
              id="bill-notes"
              name="notes"
              rows="2"
              maxlength="2000"
              class="mt-1.5 w-full rounded-md border border-input bg-transparent px-3 py-2 text-sm"
            >{@form["notes"]}</textarea>
          </section>
        </div>
        
        <aside class="max-w-md 2xl:sticky 2xl:top-20 2xl:self-start">
          <.section_heading title="Summary" />
          <dl
            id="bill-summary"
            class="divide-y divide-border border-y border-border text-sm tabular-nums"
          >
            <div class="flex justify-between py-2.5">
              <dt class="text-muted-foreground">Taxable value</dt><dd>{money(@totals.subtotal)}</dd>
            </div>
            
            <div :if={@intra?} class="flex justify-between py-2.5">
              <dt class="text-muted-foreground">CGST</dt><dd>{money(@totals.cgst)}</dd>
            </div>
            
            <div :if={@intra?} class="flex justify-between py-2.5">
              <dt class="text-muted-foreground">SGST</dt><dd>{money(@totals.sgst)}</dd>
            </div>
            
            <div :if={!@intra?} class="flex justify-between py-2.5">
              <dt class="text-muted-foreground">IGST</dt><dd>{money(@totals.igst)}</dd>
            </div>
            
            <div :if={!Decimal.eq?(@totals.round_off, 0)} class="flex justify-between py-2.5">
              <dt class="text-muted-foreground">Round off</dt><dd>{money(@totals.round_off)}</dd>
            </div>
            
            <div class="flex justify-between py-2.5 font-semibold">
              <dt>Bill total</dt><dd id="bill-total">{money(@totals.grand_total)}</dd>
            </div>
          </dl>
          
          <p class="mt-3 text-xs text-tertiary-foreground">
            {if @vendor, do: "#{@vendor.name} is in #{@vendor.state}; ", else: ""} {if @intra?,
              do: "same state as #{Company.home_state()}: CGST + SGST.",
              else: "inter-state: IGST."}
          </p>
          
          <div class="mt-5 flex gap-2">
            <.button id="save-bill" type="submit" phx-disable-with="Saving…">Save bill</.button>
            <.link navigate={if @bill, do: ~p"/bills/#{@bill}", else: ~p"/bills"}>
              <.button type="button" variant="ghost">Cancel</.button>
            </.link>
          </div>
        </aside>
      </form>
    </Layouts.app>
    """
  end
end
