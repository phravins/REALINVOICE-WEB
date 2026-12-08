defmodule RealinvoiceCloudWeb.CoreComponents do
  @moduledoc """
  The app's components, drawn with the TransAcct UI kit
  (`assets/css/transacct-ui.css`) so the web back office matches the desktop app:
  dense tables (`.dt`), compact fields (`.field`, `.input`, `.select`), `.btn`
  buttons, soft `.tag`s and toasts.

  `button/1`, `input/1`, `textarea/1`, `label/1`, `badge/1`, the `form_*` and the
  `table*` components keep **SaladUI's attributes**, so pages written against
  SaladUI keep working; only their markup and classes are the kit's. SaladUI
  itself is still used for icons (see `RealinvoiceCloudWeb.html_helpers/0`).

  Every colour comes from the design tokens in `assets/css/app.css` through
  `assets/css/realinvoice-bridge.css`, so it follows the light/dark theme.
  """
  use Phoenix.Component
  use Gettext, backend: RealinvoiceCloudWeb.Gettext

  alias Phoenix.LiveView.JS
  alias RealinvoiceCloud.Accounts
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Receipts
  alias RealinvoiceCloudWeb.Banner
  import SaladUI.Icon, only: [icon: 1]

  attr :edit_path, :string, required: true
  attr :record_id, :integer, required: true
  attr :label, :string, required: true
  attr :confirmation, :string, default: nil
  attr :editable, :boolean, default: true
  attr :deletable, :boolean, default: true
  attr :download_path, :string, default: nil, doc: "a controller download; shown when set"
  attr :delete_event, :string, default: "delete"
  attr :delete_verb, :string, default: "Delete"

  attr :delete_disabled_reason, :string,
    default: nil,
    doc: "when set, the delete button is shown disabled with this as its tooltip"

  def row_actions(assigns) do
    ~H"""
    <div class="row-actions">
      <.link
        :if={@editable}
        navigate={@edit_path}
        aria-label={"Edit #{@label}"}
        title={"Edit #{@label}"}
        class="btn btn-icon"
      >
        <.icon name="hero-pencil-square" class="size-4" />
      </.link>

      <a
        :if={@download_path}
        href={@download_path}
        aria-label={"Download #{@label}"}
        title={"Download #{@label} as PDF"}
        class="btn btn-icon"
      >
        <.icon name="hero-arrow-down-tray" class="size-4" />
      </a>

      <%!-- The tooltip sits on a wrapper: a disabled button takes no pointer
      events, so its own title would never show. --%>
      <span
        :if={@deletable}
        class={["inline-flex", @delete_disabled_reason && "cursor-not-allowed"]}
        title={@delete_disabled_reason || "#{@delete_verb} #{@label}"}
      >
        <button
          type="button"
          disabled={!is_nil(@delete_disabled_reason)}
          class="btn btn-icon is-danger"
          phx-click={is_nil(@delete_disabled_reason) && @delete_event}
          phx-value-id={@record_id}
          data-confirm={@confirmation}
          data-confirm-tone="danger"
          data-confirm-ok={@delete_verb}
          aria-label={"#{@delete_verb} #{@label}"}
        >
          <.icon name="hero-trash" class="size-4" />
        </button>
      </span>
    </div>
    """
  end

  @doc """
  Renders flash notices.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash
        id="welcome-back"
        kind={:info}
        phx-mounted={show("#welcome-back") |> JS.remove_attribute("hidden")}
        hidden
      >
        Welcome Back!
      </.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"

  attr :placement, :string,
    values: ~w(bottom top),
    default: "bottom",
    doc: "kept for callers; position comes from the `.toasts` container"

  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      class={["toast", @kind == :info && "toast-info", @kind == :error && "toast-error"]}
      {@rest}
    >
      <.icon :if={@kind == :info} name="hero-check-circle-solid" class="toast-icon" />
      <.icon :if={@kind == :error} name="hero-exclamation-circle-solid" class="toast-icon" />
      <div class="min-w-0 flex-1 text-ink">
        <p :if={@title} class="font-semibold">{@title}</p>
        <p class="text-ink-2">{msg}</p>
      </div>
      <button type="button" class="btn btn-icon btn-xs" aria-label={gettext("close")}>
        <.icon name="hero-x-mark" class="size-4" />
      </button>
    </div>
    """
  end

  @doc """
  A one-line explainer at the top of a money register saying which way the
  money moves, so Receipts (in) and Vendor payments (out) cannot be mistaken
  for each other.

      <.money_flow_note id="receipts-intro" direction="in">…</.money_flow_note>
  """
  attr :id, :string, required: true
  attr :direction, :string, values: ~w(in out), required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def money_flow_note(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "callout border-l-4 text-ink-2",
        @class,
        @direction == "in" && "border-l-chart-3",
        @direction == "out" && "border-l-chart-1"
      ]}
    >
      <span class={[
        "mt-0.5 flex size-6 shrink-0 items-center justify-center rounded-full",
        @direction == "in" && "bg-chart-3/15 text-chart-3",
        @direction == "out" && "bg-chart-1/15 text-chart-1"
      ]}>
        <.icon
          name={if(@direction == "in", do: "hero-arrow-down-left", else: "hero-arrow-up-right")}
          class="size-3.5"
        />
      </span>

      <div>{render_slot(@inner_block)}</div>
    </div>
    """
  end

  @doc """
  The RealInvoice logo (`priv/static/images/realinvoice-mark.svg`), the same
  file the browser tab uses.

      <.brand_mark class="size-7" />
  """
  attr :class, :any, default: "size-7"

  def brand_mark(assigns) do
    ~H"""
    <img src="/images/realinvoice-mark.svg" alt="RealInvoice" class={["shrink-0", @class]} />
    """
  end

  @doc """
  The serial-number column: `sno_head/1` in the header row, `sno_cell/1` first
  in each body row. The number itself comes from a CSS counter (`.sno-cell` in
  `app.css`), so it stays right for streams, live inserts and filtering.
  """
  def sno_head(assigns) do
    ~H"""
    <th class="sno-col cell-id"><span class="th">S.No</span></th>
    """
  end

  def sno_cell(assigns) do
    ~H"""
    <td class="sno-cell cell-id"></td>
    """
  end

  @doc """
  A list of records as a table, with one `:col` slot per column and an
  optional `:action` slot for the row's buttons.

      <.record_table id="vendors" rows={@vendors} row_id={&"vendor-\#{&1.id}"}>
        <:col :let={v} label="Name">{v.name}</:col>
        <:col :let={v} label="Owed" align="right">{money(v.owed)}</:col>
      </.record_table>
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil
  attr :row_class, :any, default: nil
  attr :serial, :boolean, default: true, doc: "show the S.No column first"

  slot :col, required: true do
    attr :label, :string
    attr :icon, :string, doc: "defaults to `header_icon/1` of the label"
    attr :align, :string
    attr :class, :string
  end

  slot :action
  slot :foot

  def record_table(assigns) do
    ~H"""
    <div class="dt-wrap">
      <table id={@id} class="dt">
        <thead>
          <tr>
            <.sno_head :if={@serial} />
            <th :for={col <- @col} class={col[:align] == "right" && "num"}>
              <.th icon={col[:icon] || header_icon(col[:label])}>{col[:label]}</.th>
            </th>
            <th :if={@action != []} class="cell-actions"><span class="sr-only">Actions</span></th>
          </tr>
        </thead>

        <tbody>
          <tr
            :for={row <- @rows}
            id={@row_id && @row_id.(row)}
            class={@row_class && @row_class.(row)}
          >
            <.sno_cell :if={@serial} />
            <td :for={col <- @col} class={[col[:align] == "right" && "num", col[:class]]}>
              {render_slot(col, row)}
            </td>

            <td :if={@action != []} class="cell-actions">
              {render_slot(@action, row)}
            </td>
          </tr>
          {render_slot(@foot)}
        </tbody>
      </table>
    </div>
    """
  end

  @doc """
  A labelled form field with its errors: text-like inputs, a textarea, a
  select (pass `options` as `[{label, value}]`) or a checkbox.

      <.field_row field={@form[:legal_name]} label="Legal name" />
      <.field_row field={@form[:state]} label="State" type="select" options={@states} />
  """
  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :type, :string, default: "text"
  attr :options, :list, default: []
  attr :prompt, :string, default: nil
  attr :hint, :string, default: nil
  attr :class, :any, default: nil

  attr :rest, :global,
    include: ~w(placeholder maxlength min max step rows autocomplete inputmode required disabled)

  def field_row(assigns) do
    assigns =
      assign(assigns, :errors, Enum.map(assigns.field.errors, &translate_error/1))

    ~H"""
    <div class={["field", @class]}>
      <%= if @type == "checkbox" do %>
        <label class="check-label">
          <input type="hidden" name={@field.name} value="false" />
          <input
            type="checkbox"
            id={@field.id}
            name={@field.name}
            value="true"
            checked={@field.value in [true, "true"]}
            class="checkbox"
            {@rest}
          /> {@label}
        </label>
      <% else %>
        <label for={@field.id} class="field-label">{@label}</label>
        <%= cond do %>
          <% @type == "select" -> %>
            <.select_input
              id={@field.id}
              name={@field.name}
              value={@field.value}
              prompt={@prompt}
              class={["w-full", @errors != [] && "is-invalid"]}
              {@rest}
            >
              <option
                :for={{label, value} <- @options}
                value={value}
                selected={to_string(@field.value) == to_string(value)}
              >
                {label}
              </option>
            </.select_input>
          <% @type == "textarea" -> %>
            <textarea
              id={@field.id}
              name={@field.name}
              class={["textarea w-full", @errors != [] && "is-invalid"]}
              {@rest}
            >{Phoenix.HTML.Form.normalize_value("textarea", @field.value)}</textarea>
          <% true -> %>
            <input
              type={@type}
              id={@field.id}
              name={@field.name}
              value={Phoenix.HTML.Form.normalize_value(@type, @field.value)}
              class={["input w-full", @errors != [] && "is-invalid"]}
              {@rest}
            />
        <% end %>
      <% end %>

      <p :if={@hint} class="field-hint">{@hint}</p>

      <p :for={error <- @errors} class="field-error">
        <.icon name="hero-exclamation-circle-mini" class="size-4" />{error}
      </p>
    </div>
    """
  end

  @doc """
  A native `<select>`, styled as the kit's `.select`.

  SaladUI's own `select/1` builds its hidden input in JavaScript after mount, so
  its value is invisible to `phx-change` on first render and to
  `render_change/2` in tests. Filter forms need a value the server can read
  every time, so they use this instead; SaladUI's select stays the right choice
  for rich in-page selection that is driven by its own events.

  ## Examples

      <.select_input name="node" value={@filters["node"]} prompt="All nodes">
        <option :for={node <- @nodes} value={node} selected={@filters["node"] == node}>
          {node}
        </option>
      </.select_input>
  """
  attr :id, :string, default: nil
  attr :name, :string, required: true
  attr :value, :any, default: nil
  attr :prompt, :string, default: nil, doc: "a blank leading option, e.g. \"All nodes\""
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(disabled required)
  slot :inner_block, required: true

  def select_input(assigns) do
    ~H"""
    <select id={@id} name={@name} class={["select", @class || "w-full"]} {@rest}>
      <option :if={@prompt} value="" selected={@value in [nil, ""]}>{@prompt}</option>
      {render_slot(@inner_block)}
    </select>
    """
  end

  @doc """
  A person's avatar: their uploaded photo, or their initials on the colour of
  their generated banner, so the two read as a set.

  The background colour is generated per person (see
  `RealinvoiceCloudWeb.Banner.accent/1`), which is why it is an inline style
  rather than a design token.
  """
  attr :user, :map, required: true
  attr :size, :string, values: ~w(sm md lg xl), default: "md"
  attr :class, :any, default: nil
  attr :rest, :global

  def user_avatar(assigns) do
    assigns =
      assigns
      |> assign(:initials, avatar_initials(assigns.user))
      |> assign(:accent, Banner.accent(assigns.user))

    ~H"""
    <span
      class={[
        "relative inline-flex shrink-0 items-center justify-center overflow-hidden rounded-full",
        avatar_size(@size),
        @class
      ]}
      {@rest}
    >
      <img
        :if={@user.avatar_path}
        src={@user.avatar_path}
        alt=""
        class="size-full object-cover"
      />
      <span
        :if={!@user.avatar_path}
        class="flex size-full items-center justify-center font-semibold tracking-wide text-white"
        style={"background-color: #{@accent}"}
      >
        {@initials}
      </span>
    </span>
    """
  end

  defp avatar_size("sm"), do: "size-7 text-2xs"
  defp avatar_size("md"), do: "size-10 text-xs"
  defp avatar_size("lg"), do: "size-16 text-base"
  defp avatar_size("xl"), do: "size-28 text-xl sm:size-36 sm:text-2xl"

  defp avatar_initials(user) do
    user
    |> Accounts.display_name()
    |> String.split()
    |> Enum.take(2)
    |> Enum.map_join(&String.upcase(String.first(&1)))
  end

  @doc """
  A centred icon + message block for screens that have nothing to show yet.

  The kit's `.empty` block.

  ## Examples

      <.empty_state icon="hero-inbox" title="No data yet" message="Nothing here.">
        Optional longer explanation.
      </.empty_state>
  """
  attr :icon, :string, default: "hero-inbox"
  attr :title, :string, required: true
  attr :message, :string, required: true
  slot :inner_block, doc: "optional supporting copy under the message"

  def empty_state(assigns) do
    ~H"""
    <div class="empty">
      <span class="empty-icon"><.icon name={@icon} /></span>
      <p class="empty-title">{@title}</p>
      <p class="text-ink-2">{@message}</p>
      <p :if={@inner_block != []} class="max-w-md text-ink-3">{render_slot(@inner_block)}</p>
    </div>
    """
  end

  @doc """
  Label/value rows — the kit's `.fields` record grid.

  ## Examples

      <.detail_list>
        <:row label="Email">admin@example.com</:row>
        <:row label="Role">owner</:row>
      </.detail_list>
  """
  attr :class, :any, default: nil

  slot :row, doc: "one label/value pair" do
    attr :label, :string, required: true
  end

  def detail_list(assigns) do
    ~H"""
    <dl class={["fields tabular-nums sm:grid-cols-[12rem_minmax(0,1fr)]", @class]}>
      <%= for row <- @row do %>
        <dt>{row.label}</dt>
        <dd class="min-w-0">{render_slot(row)}</dd>
      <% end %>
    </dl>
    """
  end

  @doc """
  A section heading (the kit's `.section-title`) with an optional line under it.
  """
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :class, :any, default: nil

  def section_heading(assigns) do
    ~H"""
    <div class={["mb-3", @class]}>
      <h2 class="section-title mb-0">{@title}</h2>
      <p :if={@description} class="mt-0.5 text-ink-2">{@description}</p>
    </div>
    """
  end

  @doc """
  An invoice's standing as a tag: Cancelled, Credited (credited to nothing),
  Paid, Overdue (past its due date with something owing), Part-paid or Unpaid.

  Pass `received`, what receipts have settled on it (from
  `Receipts.received_by_invoice/1`, looked up once for the whole list), so no
  row runs its own query. Counter and cash/card/UPI sales are paid at sale.
  """
  attr :invoice, :map, required: true
  attr :received, :any, default: nil
  attr :today, Date, default: nil
  attr :rest, :global

  def invoice_status(assigns) do
    {label, color} = invoice_standing(assigns.invoice, assigns.received, assigns.today)
    assigns = assign(assigns, label: label, color: color)

    ~H"""
    <.tag color={@color} dot {@rest}>{@label}</.tag>
    """
  end

  defp invoice_standing(invoice, received, today) do
    received = received || Decimal.new("0.00")
    owed = Receipts.outstanding(invoice, received)
    today = today || Date.utc_today()

    cond do
      invoice.status == "cancelled" ->
        {"Cancelled", "outline"}

      Sales.credited?(invoice) and not Decimal.gt?(Sales.net_total(invoice), 0) ->
        {"Credited", "blue"}

      not Decimal.gt?(owed, 0) ->
        {"Paid", "green"}

      invoice.due_date && Date.compare(invoice.due_date, today) == :lt ->
        {"Overdue", "red"}

      Decimal.gt?(received, 0) ->
        {"Part-paid", "yellow"}

      true ->
        {"Unpaid", "gray"}
    end
  end

  ## Kit components
  #
  # `button/1`, `input/1`, `textarea/1`, `label/1`, `badge/1`, the `form_*` and
  # `table*` components below take SaladUI's attributes (variant, size, field,
  # class …) so existing callers keep working, and render the kit's markup.

  @doc """
  A button, or a link styled as one when given `href`, `navigate` or `patch`.

  `variant` accepts SaladUI's names and the kit's: `default`/`primary` (brand),
  `outline`/`secondary` (plain), `ghost`, `destructive`/`danger`, `dark`,
  `success` and `link`. `size` is `default`, `sm`, `xs`, `icon`, `lg` or `xl`.

      <.button>Save</.button>
      <.button variant="outline" size="sm" navigate={~p"/invoices"}>Back</.button>
  """
  attr :type, :string, default: nil
  attr :class, :any, default: nil
  attr :variant, :string, default: "default"
  attr :size, :string, default: "default"

  attr :rest, :global,
    include: ~w(href navigate patch method download replace disabled form name value)

  slot :inner_block, required: true

  def button(assigns) do
    assigns =
      assign(assigns, :classes, [
        assigns.variant != "link" && "btn",
        button_variant(assigns.variant),
        button_size(assigns.size),
        assigns.class
      ])

    if assigns.rest[:href] || assigns.rest[:navigate] || assigns.rest[:patch] do
      ~H"""
      <.link class={@classes} {@rest}>{render_slot(@inner_block)}</.link>
      """
    else
      ~H"""
      <button type={@type} class={@classes} {@rest}>{render_slot(@inner_block)}</button>
      """
    end
  end

  defp button_variant(variant) when variant in ~w(default primary), do: "btn-primary"
  defp button_variant(variant) when variant in ~w(destructive danger), do: "btn-danger"
  defp button_variant("ghost"), do: "btn-ghost"
  defp button_variant("dark"), do: "btn-dark"
  defp button_variant("success"), do: "btn-success"
  defp button_variant("link"), do: "link"
  defp button_variant(_outline_or_secondary), do: nil

  defp button_size("sm"), do: "btn-sm"
  defp button_size("xs"), do: "btn-xs"
  defp button_size("icon"), do: "btn-icon"
  defp button_size(_default), do: nil

  @doc """
  A bare input (`.input`), with SaladUI's API: pass `field` for a form field,
  or `name`/`value`. Labels and errors come from the surrounding
  `form_item`/`form_label`/`form_message`, or use `field_row/1`.
  """
  attr :id, :any, default: nil
  attr :name, :any, default: nil
  attr :value, :any
  attr :type, :string, default: "text"
  attr :"default-value", :any
  attr :field, Phoenix.HTML.FormField
  attr :class, :any, default: nil

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(assigns) do
    assigns = assigns |> prepare_field() |> assign(:invalid?, field_invalid?(assigns[:field]))

    ~H"""
    <input
      type={@type}
      id={@id}
      name={@name}
      value={Phoenix.HTML.Form.normalize_value(@type, @value)}
      class={[
        @type not in ~w(checkbox radio) && "input",
        @type not in ~w(checkbox radio) && !width_class?(@class) && "w-full",
        @invalid? && "is-invalid",
        @class
      ]}
      {@rest}
    />
    """
  end

  @doc "A multi-line input (`.textarea`), with SaladUI's API."
  attr :id, :any, default: nil
  attr :name, :any, default: nil
  attr :value, :any
  attr :field, Phoenix.HTML.FormField
  attr :class, :any, default: nil

  attr :rest, :global,
    include: ~w(disabled form rows cols placeholder maxlength readonly required)

  def textarea(assigns) do
    assigns = assigns |> prepare_field() |> assign(:invalid?, field_invalid?(assigns[:field]))

    ~H"""
    <textarea
      id={@id}
      name={@name}
      class={["textarea w-full", @invalid? && "is-invalid", @class]}
      {@rest}
    >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
    """
  end

  # A caller's own width (`w-36`, `min-w-40`…) replaces the default full width:
  # both are width utilities, and Tailwind would otherwise pick one by its own
  # ordering, not the caller's intent.
  defp width_class?(class) when is_binary(class),
    do: class |> String.split() |> Enum.any?(&String.match?(&1, ~r/^(min-|max-)?w-/))

  defp width_class?(_class), do: false

  # SaladUI's field handling: a form field supplies id, name and value unless
  # the caller gave them.
  defp prepare_field(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    assigns
    |> assign(:id, assigns.id || field.id)
    |> assign(:name, assigns.name || field.name)
    |> assign_new(:value, fn -> field.value end)
  end

  defp prepare_field(assigns) do
    assign_new(assigns, :value, fn -> assigns[:"default-value"] end)
  end

  defp field_invalid?(%Phoenix.HTML.FormField{} = field),
    do: Phoenix.Component.used_input?(field) and field.errors != []

  defp field_invalid?(_field), do: false

  @doc "A field label (`.field-label`)."
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(for form)
  slot :inner_block, required: true

  def label(assigns) do
    ~H"""
    <label class={["field-label", @class]} {@rest}>{render_slot(@inner_block)}</label>
    """
  end

  @doc "One form field: wraps a label, control and message (`.field`)."
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def form_item(assigns) do
    ~H"""
    <div class={["field", @class]} {@rest}>{render_slot(@inner_block)}</div>
    """
  end

  @doc "A form field's label; turns red when the field has errors."
  attr :class, :any, default: nil
  attr :field, Phoenix.HTML.FormField, default: nil
  attr :for, :string, default: nil
  attr :error, :boolean, default: false
  attr :rest, :global
  slot :inner_block, required: true

  def form_label(assigns) do
    assigns = assign(assigns, :error, assigns.error || field_invalid?(assigns.field))

    ~H"""
    <label
      for={(@field && @field.id) || @for}
      class={["field-label", @error && "text-neg", @class]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </label>
    """
  end

  @doc "Wraps a form control. Renders its content as is."
  slot :inner_block, required: true

  def form_control(assigns) do
    ~H"""
    {render_slot(@inner_block)}
    """
  end

  @doc "A hint under a field (`.field-hint`)."
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def form_description(assigns) do
    ~H"""
    <p class={["field-hint", @class]} {@rest}>{render_slot(@inner_block)}</p>
    """
  end

  @doc """
  A field's first error (`.field-error`), from `field` or `errors`, or a
  message given as the inner block.
  """
  attr :field, Phoenix.HTML.FormField, default: nil
  attr :errors, :any, default: []
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block

  def form_message(assigns) do
    field_errors =
      case assigns.field do
        %Phoenix.HTML.FormField{} = field ->
          if field_invalid?(field), do: Enum.map(field.errors, &translate_error/1), else: []

        _ ->
          []
      end

    assigns = assign(assigns, :message, List.first(assigns.errors) || List.first(field_errors))

    ~H"""
    <p :if={(msg = render_slot(@inner_block)) || @message} class={["field-error", @class]} {@rest}>
      <.icon name="hero-exclamation-circle-mini" class="size-4" />{msg || @message}
    </p>
    """
  end

  @doc """
  A small label (`.tag`), with SaladUI's badge variants: `default` (brand
  tint), `secondary` (gray), `destructive` (red), `outline`. Pass `color` for
  any kit tag colour instead.
  """
  attr :variant, :string, default: "default"
  attr :color, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def badge(assigns) do
    color =
      assigns.color ||
        case assigns.variant do
          "secondary" -> "gray"
          "destructive" -> "red"
          "outline" -> "outline"
          _default -> "orange"
        end

    assigns = assign(assigns, :tag_color, color)

    ~H"""
    <span class={["tag", "tag-#{@tag_color}", @class]} {@rest}>{render_slot(@inner_block)}</span>
    """
  end

  @doc """
  A soft coloured label, e.g. a status.

      <.tag color="green" dot>Paid</.tag>
  """
  attr :color, :string, default: "gray"
  attr :dot, :boolean, default: false
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def tag(assigns) do
    ~H"""
    <span class={["tag", "tag-#{@color}", @class]} {@rest}>
      <span :if={@dot} class="dot"></span>{render_slot(@inner_block)}
    </span>
    """
  end

  @doc """
  A letter avatar whose colour comes from the name, so the same record always
  gets the same colour. For people with a photo, use `user_avatar/1`.
  """
  attr :name, :string, required: true
  attr :round, :boolean, default: false
  attr :size, :string, default: nil, values: [nil, "lg", "xl"]
  attr :class, :any, default: nil

  def avatar(assigns) do
    name = to_string(assigns.name)

    assigns =
      assign(assigns,
        letter: name |> String.trim() |> String.first() |> Kernel.||("?") |> String.upcase(),
        color: "avatar-c#{:erlang.phash2(name, 8)}"
      )

    ~H"""
    <span
      class={["avatar", @color, @round && "avatar-round", @size && "avatar-#{@size}", @class]}
      aria-hidden="true"
    >
      {@letter}
    </span>
    """
  end

  @doc "A record name with its avatar, as in a table's first column."
  attr :name, :string, required: true
  attr :round, :boolean, default: false
  attr :class, :any, default: nil

  def chip(assigns) do
    ~H"""
    <span class={["chip", @class]}>
      <.avatar name={@name} round={@round} />
      <span>{@name}</span>
    </span>
    """
  end

  @doc """
  A table header label with a leading icon.

      <th><.th icon="hero-calendar">Date</.th></th>
  """
  attr :icon, :string, default: nil
  slot :inner_block, required: true

  def th(assigns) do
    ~H"""
    <span class="th"><.icon :if={@icon} name={@icon} />{render_slot(@inner_block)}</span>
    """
  end

  @doc "A table (`.dt`) in a scrolling wrapper, with SaladUI's table API."
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def table(assigns) do
    ~H"""
    <div class="dt-wrap">
      <table id={@id} class={["dt", @class]} {@rest}>{render_slot(@inner_block)}</table>
    </div>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def table_header(assigns) do
    ~H"""
    <thead class={@class} {@rest}>{render_slot(@inner_block)}</thead>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def table_body(assigns) do
    ~H"""
    <tbody class={@class} {@rest}>{render_slot(@inner_block)}</tbody>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def table_footer(assigns) do
    ~H"""
    <tfoot class={@class} {@rest}>{render_slot(@inner_block)}</tfoot>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def table_row(assigns) do
    ~H"""
    <tr class={@class} {@rest}>{render_slot(@inner_block)}</tr>
    """
  end

  @doc """
  A header cell with an optional leading `icon`; `text-right` in `class` makes
  it a right-aligned number column.
  """
  attr :class, :any, default: nil
  attr :icon, :string, default: nil
  attr :scope, :string, default: "col"
  attr :rest, :global
  slot :inner_block, required: true

  def table_head(assigns) do
    ~H"""
    <th scope={@scope} class={[numeric_class?(@class) && "num", @class]} {@rest}>
      <.th icon={@icon}>{render_slot(@inner_block)}</.th>
    </th>
    """
  end

  @header_icons %{
    "amount" => "hero-currency-rupee",
    "balance" => "hero-scale",
    "bill no" => "hero-hashtag",
    "category" => "hero-tag",
    "code" => "hero-hashtag",
    "customer" => "hero-user",
    "date" => "hero-calendar",
    "description" => "hero-bars-3-bottom-left",
    "due" => "hero-clock",
    "email" => "hero-envelope",
    "gst" => "hero-receipt-percent",
    "gstin" => "hero-identification",
    "hsn/sac" => "hero-qr-code",
    "invoice no" => "hero-hashtag",
    "mobile" => "hero-phone",
    "mode" => "hero-credit-card",
    "name" => "hero-user",
    "node" => "hero-computer-desktop",
    "number" => "hero-hashtag",
    "owed" => "hero-scale",
    "place of supply" => "hero-map-pin",
    "rate" => "hero-currency-rupee",
    "status" => "hero-check-circle",
    "tax" => "hero-receipt-percent",
    "total" => "hero-currency-rupee",
    "vendor" => "hero-building-storefront",
    "when" => "hero-clock",
    "who" => "hero-user"
  }

  @doc """
  The icon a column header gets from its label (`"Date"` → a calendar), so
  registers share one vocabulary of header icons. `nil` for labels not listed.
  """
  def header_icon(label) when is_binary(label),
    do: Map.get(@header_icons, label |> String.trim() |> String.downcase())

  def header_icon(_label), do: nil

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def table_cell(assigns) do
    ~H"""
    <td class={[numeric_class?(@class) && "num", @class]} {@rest}>{render_slot(@inner_block)}</td>
    """
  end

  # Right-aligned cells hold amounts; the kit's `.num` gives them tabular
  # figures and keeps them on one line.
  defp numeric_class?(class) when is_binary(class), do: String.contains?(class, "text-right")
  defp numeric_class?(_class), do: false

  @doc """
  A button that opens a small popover menu. Closes on outside click.
  """
  attr :id, :string, required: true
  attr :align, :string, default: "right", values: ~w(left right full)
  attr :class, :any, default: nil
  attr :menu_class, :any, default: nil

  slot :trigger, required: true do
    attr :class, :any
    attr :disabled, :boolean
    attr :label, :string
  end

  slot :inner_block, required: true

  def dropdown(assigns) do
    assigns = assign(assigns, :trig, List.first(assigns.trigger))

    ~H"""
    <div class={["dropdown", @class]} id={@id}>
      <button
        type="button"
        id={"#{@id}-trigger"}
        class={@trig[:class] || "btn"}
        disabled={@trig[:disabled]}
        aria-label={@trig[:label]}
        aria-haspopup="menu"
        phx-click={JS.toggle(to: "##{@id}-menu", display: "block")}
      >
        {render_slot(@trigger)}
      </button>
      <div
        id={"#{@id}-menu"}
        class={["menu-pop", "align-#{@align}", @align == "full" && "full", @menu_class]}
        style="display: none"
        role="menu"
        phx-click-away={JS.hide(to: "##{@id}-menu")}
      >
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  @doc """
  A server-controlled modal: render it with `:if` and close it via `on_close`.

  By default a right-hand side panel (record/form editing); `variant="dialog"`
  for a centred dialog, `wide` for a larger panel.
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :on_close, :string, default: "close_modal"
  attr :variant, :string, default: "panel", values: ~w(panel dialog)
  attr :wide, :boolean, default: false
  attr :icon, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def modal(assigns) do
    ~H"""
    <div
      id={@id}
      class={["modal", @variant == "dialog" && "is-dialog", @wide && "is-wide"]}
      role="dialog"
      aria-modal="true"
      aria-labelledby={"#{@id}-title"}
      phx-window-keydown={@on_close}
      phx-key="escape"
    >
      <div class="modal-backdrop" phx-click={@on_close}></div>
      <div class={["modal-panel", @class]}>
        <div class="modal-head">
          <.icon :if={@icon} name={@icon} class="size-4 text-ink-3" />
          <h3 id={"#{@id}-title"}>{@title}</h3>
          <button type="button" class="btn btn-icon" phx-click={@on_close} aria-label="Close">
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
        <div class="modal-body">
          {render_slot(@inner_block)}
        </div>
      </div>
    </div>
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-in duration-200", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    if count = opts[:count] do
      Gettext.dngettext(RealinvoiceCloudWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(RealinvoiceCloudWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end
end
