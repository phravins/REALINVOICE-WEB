defmodule RealinvoiceCloudWeb.Settings.CompanyLive do
  @moduledoc """
  The business profile printed on every invoice: legal name, address, GSTIN,
  PAN, state, contact and bank details. Owner only.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_company}}

  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Gst.States
  alias RealinvoiceCloudWeb.SettingsShell

  @impl true
  def mount(_params, _session, socket) do
    profile = Company.profile()

    {:ok,
     socket
     |> assign(:page_title, "Company")
     |> assign(:profile, profile)
     |> assign(:saved?, not is_nil(profile.id))
     |> assign(:states, Enum.map(States.names(), &{&1, &1}))
     |> assign(:form, to_form(Company.change_profile(profile)))}
  end

  @impl true
  def handle_event("validate", %{"profile" => params}, socket) do
    changeset =
      socket.assigns.profile
      |> Company.change_profile(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"profile" => params}, socket) do
    case Company.update_profile(socket.assigns.current_scope, params) do
      {:ok, profile} ->
        {:noreply,
         socket
         |> assign(profile: profile, saved?: true)
         |> assign(:form, to_form(Company.change_profile(profile)))
         |> put_flash(:info, "Company profile saved.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <SettingsShell.shell flash={@flash} current_scope={@current_scope} tab={:company}>
      <p
        :if={!@saved?}
        class="mb-6 rounded-lg border border-border bg-muted/40 p-3 text-sm text-muted-foreground"
      >
        These details were prefilled from the server's start-up settings. Check them and save —
        every tax invoice prints them.
      </p>

      <.form for={@form} id="company-form" phx-change="validate" phx-submit="save" class="space-y-8">
        <section>
          <.section_heading title="Business" />
          <div class="grid gap-4 sm:grid-cols-2">
            <.field_row field={@form[:legal_name]} label="Legal name" required />
            <.field_row field={@form[:trade_name]} label="Trade name (if different)" />
            <.field_row
              field={@form[:address]}
              label="Registered address"
              type="textarea"
              rows="3"
              class="sm:col-span-2"
            />
            <.field_row field={@form[:phone]} label="Phone" type="tel" />
            <.field_row field={@form[:email]} label="Email" type="email" />
          </div>
        </section>

        <section>
          <.section_heading
            title="Tax registration"
            description="The state decides CGST + SGST or IGST on every invoice. It must match the GSTIN."
          />
          <div class="grid gap-4 sm:grid-cols-3">
            <.field_row
              field={@form[:gstin]}
              label="GSTIN"
              maxlength="15"
              class="uppercase"
              autocomplete="off"
            />
            <.field_row field={@form[:pan]} label="PAN" maxlength="10" autocomplete="off" />
            <.field_row
              field={@form[:state]}
              label="State"
              type="select"
              options={@states}
              prompt="Choose a state"
            />
          </div>
        </section>

        <section>
          <.section_heading
            title="Getting paid"
            description="Printed on invoices so customers know where to pay."
          />
          <div class="grid gap-4 sm:grid-cols-2">
            <.field_row field={@form[:bank_name]} label="Bank" />
            <.field_row field={@form[:bank_account]} label="Account number" autocomplete="off" />
            <.field_row field={@form[:ifsc]} label="IFSC" maxlength="11" />
            <.field_row field={@form[:upi_id]} label="UPI ID" />
            <.field_row
              field={@form[:invoice_terms]}
              label="Terms printed on invoices"
              type="textarea"
              rows="3"
              class="sm:col-span-2"
            />
          </div>
        </section>

        <.button id="save-company" phx-disable-with="Saving…">Save company profile</.button>
      </.form>
    </SettingsShell.shell>
    """
  end
end
