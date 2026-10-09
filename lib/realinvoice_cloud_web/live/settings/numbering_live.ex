defmodule RealinvoiceCloudWeb.Settings.NumberingLive do
  @moduledoc """
  How the office numbers the documents it raises. Owner only. Changing a
  series never renumbers documents already issued.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_company}}

  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Company.NumberSeries
  alias RealinvoiceCloudWeb.SettingsShell

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Numbering") |> load()}
  end

  defp load(socket) do
    forms =
      Map.new(Company.list_number_series(), fn series ->
        {series.doc_type, to_form(Company.change_number_series(series), as: series.doc_type)}
      end)

    socket
    |> assign(:series, Company.list_number_series())
    |> assign(:forms, forms)
  end

  @impl true
  def handle_event("save", %{"doc_type" => doc_type} = params, socket) do
    series = Enum.find(socket.assigns.series, &(&1.doc_type == doc_type))
    attrs = Map.get(params, doc_type, %{})

    case Company.update_number_series(socket.assigns.current_scope, series, attrs) do
      {:ok, saved} ->
        {:noreply,
         socket
         |> load()
         |> put_flash(:info, "#{NumberSeries.label(saved.doc_type)} numbering saved.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         assign(
           socket,
           :forms,
           Map.put(socket.assigns.forms, doc_type, to_form(changeset, as: doc_type))
         )}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <SettingsShell.shell flash={@flash} current_scope={@current_scope} tab={:numbering}>
      <.section_heading
        title="Document numbering"
        description="With the financial year in the number, each series restarts at 1 every 1 April. Tax invoice and credit note numbers may not exceed 16 characters (Rule 46)."
      />
      <div class="space-y-4">
        <.form
          :for={series <- @series}
          for={@forms[series.doc_type]}
          id={"series-#{series.doc_type}"}
          phx-submit="save"
          class="grid items-end gap-3 rounded-lg border border-border p-4 sm:grid-cols-[1fr_8rem_7rem_auto_auto]"
        >
          <input type="hidden" name="doc_type" value={series.doc_type} />
          <div>
            <p class="text-sm font-medium">{NumberSeries.label(series.doc_type)}</p>
            
            <p class="text-xs text-tertiary-foreground tabular-nums">
              Next looks like {NumberSeries.format(series, Date.utc_today(), 1)}
            </p>
          </div>
           <.field_row field={@forms[series.doc_type][:prefix]} label="Prefix" maxlength="8" />
          <.field_row
            field={@forms[series.doc_type][:padding]}
            label="Digits"
            type="number"
            min="3"
            max="6"
          />
          <.field_row
            field={@forms[series.doc_type][:include_fy]}
            label="Year in number"
            type="checkbox"
          /> <.button type="submit" size="sm" variant="outline">Save</.button>
        </.form>
      </div>
    </SettingsShell.shell>
    """
  end
end
