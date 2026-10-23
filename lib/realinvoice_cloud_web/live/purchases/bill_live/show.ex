defmodule RealinvoiceCloudWeb.Purchases.BillLive.Show do
  @moduledoc """
  One purchase bill: its lines and tax, the vendor's scanned bill attached to
  it, and the payments that settled it.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_purchases}}

  import Ecto.Query, only: [from: 2]

  alias RealinvoiceCloud.Documents.Attachments
  alias RealinvoiceCloud.Purchases
  alias RealinvoiceCloud.Purchases.PaymentAllocation
  alias RealinvoiceCloud.Repo

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok,
     socket
     |> load(id)
     |> allow_upload(:attachment,
       accept: Attachments.accept(),
       max_entries: 5,
       max_file_size: Attachments.max_bytes()
     )}
  end

  defp load(socket, id) do
    bill = Purchases.get_bill!(id)

    payments =
      Repo.all(
        from a in PaymentAllocation,
          join: p in assoc(a, :vendor_payment),
          where: a.purchase_bill_id == ^bill.id,
          order_by: [asc: p.date],
          select: %{
            number: p.number,
            date: p.date,
            mode: p.mode,
            amount: a.amount,
            status: p.status
          }
      )

    socket
    |> assign(:page_title, bill.reference)
    |> assign(:bill, bill)
    |> assign(:payments, payments)
    |> assign(:outstanding, Purchases.bill_outstanding(bill))
  end

  @impl true
  def handle_event("validate_upload", _params, socket), do: {:noreply, socket}

  def handle_event("upload", _params, socket) do
    scope = socket.assigns.current_scope
    bill = socket.assigns.bill

    results =
      consume_uploaded_entries(socket, :attachment, fn %{path: path}, entry ->
        {:ok,
         Purchases.add_attachment(scope, bill, %{path: path, client_name: entry.client_name})}
      end)

    errors =
      for {:error, reason} <- results, do: if(is_atom(reason), do: refusal(reason), else: reason)

    socket = load(socket, bill.id)

    {:noreply,
     if(errors == [],
       do: put_flash(socket, :info, "Attached."),
       else: put_flash(socket, :error, "Not attached: " <> Enum.join(Enum.uniq(errors), "; "))
     )}
  end

  def handle_event("remove_attachment", %{"id" => id}, socket) do
    attachment = Enum.find(socket.assigns.bill.attachments, &(to_string(&1.id) == id))

    case attachment && Purchases.remove_attachment(socket.assigns.current_scope, attachment) do
      {:ok, _} ->
        {:noreply,
         socket |> load(socket.assigns.bill.id) |> put_flash(:info, "Attachment removed.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel", %{"reason" => reason}, socket) do
    case Purchases.cancel_bill(socket.assigns.current_scope, socket.assigns.bill, reason) do
      {:ok, _} ->
        {:noreply, socket |> load(socket.assigns.bill.id) |> put_flash(:info, "Bill cancelled.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:bills}
      title={"#{@bill.reference} · #{@bill.vendor.name}"}
      subtitle={"Vendor bill #{@bill.bill_no} dated #{date(@bill.bill_date)}"}
    >
      <:actions>
        <.link
          :if={@bill.status == "open" and @payments == [] and can?(@current_scope, :manage_purchases)}
          navigate={~p"/bills/#{@bill}/edit"}
        >
          <.button variant="outline" size="sm"><.icon name="hero-pencil-square" class="mr-1.5 size-4" />
          Edit</.button>
        </.link>

        <.link
          :if={
            @bill.status == "open" and Decimal.gt?(@outstanding, 0) and
              can?(@current_scope, :manage_purchases)
          }
          navigate={~p"/payments/new?#{[vendor_id: @bill.vendor_id]}"}
        >
          <.button size="sm">Record payment</.button>
        </.link>
      </:actions>

      <div class="max-w-5xl space-y-8">
        <div
          :if={@bill.status == "cancelled"}
          class="rounded-lg border border-destructive/30 bg-destructive/10 p-3 text-sm"
        >
          <span class="font-medium text-destructive">Cancelled.</span> {@bill.cancel_reason}
        </div>

        <div class="grid gap-3 sm:grid-cols-4">
          <div class="rounded-lg border border-border p-3">
            <p class="text-xs text-tertiary-foreground">Bill total</p><p class="text-base font-semibold tabular-nums">
              {money(@bill.grand_total)}
            </p>
          </div>

          <div class="rounded-lg border border-border p-3">
            <p class="text-xs text-tertiary-foreground">GST</p><p class="text-base font-semibold tabular-nums">
              {money(@bill.cgst |> Decimal.add(@bill.sgst) |> Decimal.add(@bill.igst))}
            </p>
          </div>

          <div class="rounded-lg border border-border p-3">
            <p class="text-xs text-tertiary-foreground">Paid</p><p class="text-base font-semibold tabular-nums">
              {money(@bill.paid_total)}
            </p>
          </div>

          <div class="rounded-lg border border-border p-3">
            <p class="text-xs text-tertiary-foreground">Still to pay</p><p
              id="bill-outstanding"
              class="text-base font-semibold tabular-nums"
            >
              {money(@outstanding)}
            </p>
          </div>
        </div>

        <.detail_list>
          <:row label="Vendor">
            {@bill.vendor.name}{if @bill.vendor.gstin, do: " · GSTIN #{@bill.vendor.gstin}"}
          </:row>

          <:row label="Due">{date(@bill.due_date)}</:row>

          <:row label="Tax">
            {if Decimal.gt?(@bill.igst, 0), do: "IGST (inter-state)", else: "CGST + SGST"} · input credit {if @bill.itc_eligible,
              do: "claimable",
              else: "not claimable"} {if @bill.reverse_charge, do: " · reverse charge"}
          </:row>

          <:row label="Recorded by">{@bill.created_by || "—"}</:row>

          <:row :if={@bill.notes} label="Notes">{@bill.notes}</:row>
        </.detail_list>

        <section>
          <.section_heading title="Lines" />
          <.record_table id="bill-lines" rows={@bill.lines}>
            <:col :let={l} label="Category">{l.category.name}</:col>

            <:col :let={l} label="Description">{l.description}</:col>

            <:col :let={l} label="HSN/SAC">{l.hsn_sac || "—"}</:col>

            <:col :let={l} label="Qty" align="right">{qty(l.qty)}</:col>

            <:col :let={l} label="Rate" align="right">{money(l.rate)}</:col>

            <:col :let={l} label="GST" align="right">{percent(l.tax_rate)}</:col>

            <:col :let={l} label="Taxable" align="right">{money(l.line_total)}</:col>
          </.record_table>
        </section>

        <section id="attachments">
          <.section_heading
            title="Attachments"
            description="The vendor's bill as PDF or image. Stored privately; only signed-in staff with purchase access can open it."
          />
          <ul
            :if={@bill.attachments != []}
            class="mb-4 divide-y divide-border rounded-lg border border-border"
          >
            <li
              :for={a <- @bill.attachments}
              id={"attachment-#{a.id}"}
              class="flex items-center justify-between gap-3 px-3 py-2 text-sm"
            >
              <a href={~p"/attachments/#{a}"} class="flex min-w-0 items-center gap-2 hover:underline">
                <.icon name="hero-paper-clip" class="size-4 shrink-0 text-muted-foreground" />
                <span class="truncate">{a.filename}</span>
                <span class="shrink-0 text-xs text-tertiary-foreground">{div(a.byte_size, 1024)} KB</span>
              </a>

              <.button
                :if={can?(@current_scope, :manage_purchases)}
                type="button"
                size="sm"
                variant="ghost"
                phx-click="remove_attachment"
                phx-value-id={a.id}
                data-confirm="Remove this attachment?"
                data-confirm-tone="danger"
                data-confirm-ok="Remove"
              >
                Remove
              </.button>
            </li>
          </ul>

          <form
            :if={can?(@current_scope, :manage_purchases)}
            id="attachment-form"
            phx-change="validate_upload"
            phx-submit="upload"
            class="flex flex-wrap items-center gap-3"
          >
            <.live_file_input upload={@uploads.attachment} class="text-sm" />
            <.button
              type="submit"
              size="sm"
              variant="outline"
              disabled={@uploads.attachment.entries == []}
            >Upload</.button>
            <p :for={err <- upload_errors(@uploads.attachment)} class="text-xs text-destructive">
              {upload_error(err)}
            </p>

            <p
              :for={entry <- @uploads.attachment.entries}
              class="w-full text-xs text-muted-foreground"
            >
              {entry.client_name}
              <span :for={err <- upload_errors(@uploads.attachment, entry)} class="text-destructive"> — {upload_error(
                err
              )}</span>
            </p>
          </form>
        </section>

        <section :if={@payments != []}>
          <.section_heading title="Payments" />
          <.record_table id="bill-payments" rows={@payments}>
            <:col :let={p} label="Payment">
              {p.number}{if p.status == "cancelled", do: " (cancelled)"}
            </:col>

            <:col :let={p} label="Date">{date(p.date)}</:col>

            <:col :let={p} label="Mode">{p.mode}</:col>

            <:col :let={p} label="Amount" align="right">{money(p.amount)}</:col>
          </.record_table>
        </section>

        <section
          :if={@bill.status == "open" and @payments == [] and can?(@current_scope, :manage_purchases)}
          class="rounded-lg border border-border p-4"
        >
          <.section_heading
            title="Cancel this bill"
            description="For a bill entered in error. It stays on record, marked cancelled."
          />
          <form phx-submit="cancel" class="flex flex-wrap items-end gap-3">
            <div class="min-w-64 flex-1">
              <.input name="reason" value="" required placeholder="Reason" maxlength="255" />
            </div>

            <.button
              type="submit"
              size="sm"
              variant="destructive"
              data-confirm="Cancel this bill? It stays on record, marked cancelled."
              data-confirm-tone="danger"
              data-confirm-ok="Cancel bill"
            >
              Cancel bill
            </.button>
          </form>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp upload_error(:too_large), do: "larger than 10 MB"
  defp upload_error(:not_accepted), do: "only PDF, PNG, JPEG or WebP"
  defp upload_error(:too_many_files), do: "at most 5 at a time"
  defp upload_error(_), do: "could not be uploaded"
end
