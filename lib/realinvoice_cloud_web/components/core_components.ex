defmodule RealinvoiceCloudWeb.CoreComponents do
  @moduledoc """
  App-level building blocks that sit alongside SaladUI.

  The component library for this app is [SaladUI](https://hexdocs.pm/salad_ui) —
  buttons, inputs, tables, cards, the sidebar and so on all come from there and
  are imported into every template by `RealinvoiceCloudWeb.html_helpers/0`. This
  module only keeps the few pieces SaladUI does not cover: flash notices, the JS
  show/hide transitions they use, and Ecto error translation.

  Everything here is styled from the design tokens in `assets/css/app.css`, so it
  follows the light/dark theme with the rest of the app.
  """
  use Phoenix.Component
  use Gettext, backend: RealinvoiceCloudWeb.Gettext

  alias Phoenix.LiveView.JS
  alias RealinvoiceCloud.Accounts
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
    <div class="flex items-center justify-end gap-1">
      <.link
        :if={@editable}
        navigate={@edit_path}
        aria-label={"Edit #{@label}"}
        title={"Edit #{@label}"}
        class="inline-flex size-7 shrink-0 items-center justify-center rounded-md text-muted-foreground transition-colors hover:bg-accent hover:text-accent-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
      >
        <.icon name="hero-pencil-square" class="size-4" />
      </.link>

      <a
        :if={@download_path}
        href={@download_path}
        aria-label={"Download #{@label}"}
        title={"Download #{@label} as PDF"}
        class="inline-flex size-7 shrink-0 items-center justify-center rounded-md text-muted-foreground transition-colors hover:bg-accent hover:text-accent-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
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
        <SaladUI.Button.button
          type="button"
          variant="ghost"
          size="icon"
          disabled={!is_nil(@delete_disabled_reason)}
          class="size-7 text-muted-foreground hover:bg-destructive/10 hover:text-destructive disabled:opacity-35"
          phx-click={is_nil(@delete_disabled_reason) && @delete_event}
          phx-value-id={@record_id}
          data-confirm={@confirmation}
          data-confirm-tone="danger"
          data-confirm-ok={@delete_verb}
          aria-label={"#{@delete_verb} #{@label}"}
        >
          <.icon name="hero-trash" class="size-4" />
        </SaladUI.Button.button>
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
  attr :placement, :string, values: ~w(bottom top), default: "bottom"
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
      class={[
        "fixed right-4 z-50 w-80 sm:w-96 cursor-pointer",
        if(@placement == "top", do: "top-16", else: "bottom-4"),
        "rounded-md border bg-popover px-4 py-3 text-sm shadow-lg",
        @kind == :info && "text-popover-foreground",
        @kind == :error && "border-destructive/40 text-destructive"
      ]}
      {@rest}
    >
      <p :if={@title} class="flex items-center gap-1.5 font-semibold">
        <span :if={@kind == :info} class="hero-information-circle-mini size-4" />
        <span :if={@kind == :error} class="hero-exclamation-circle-mini size-4" /> {@title}
      </p>

      <p class={["text-muted-foreground", @title && "mt-1"]}>{msg}</p>

      <p class="sr-only">{gettext("close")}</p>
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
  slot :inner_block, required: true

  def money_flow_note(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "flex items-start gap-3 rounded-md border border-l-4 border-border bg-muted/30 px-4 py-3 text-sm",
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

      <div class="text-muted-foreground">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  @doc """
  The RealInvoice mark: a tilted paper invoice with a torn edge and a ₹, on a
  brand tile, with a green "verified" check. Drawn from the theme tokens so it
  follows light and dark; `priv/static/images/realinvoice-mark.svg` is the same
  drawing in fixed colours for the browser tab.

      <.brand_mark class="size-7" />
  """
  attr :class, :any, default: "size-7"

  def brand_mark(assigns) do
    ~H"""
    <svg
      viewBox="0 0 32 32"
      class={["shrink-0", @class]}
      role="img"
      aria-label="RealInvoice"
    >
      <defs>
        <linearGradient id="ri-mark-tile" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" style="stop-color: color-mix(in oklab, var(--primary) 88%, white)" />
          <stop offset="1" style="stop-color: color-mix(in oklab, var(--primary) 80%, black)" />
        </linearGradient>
        <clipPath id="ri-mark-clip"><rect width="32" height="32" rx="8" /></clipPath>
      </defs>
      <rect width="32" height="32" rx="8" fill="url(#ri-mark-tile)" />
      <g clip-path="url(#ri-mark-clip)">
        <circle cx="27" cy="4" r="10" fill="white" opacity=".12" />
        <path d="M0 26.5c5-1.6 9.5-.6 14 .8s9 1.7 18 .2V32H0z" fill="black" opacity=".08" />
      </g>
      <g transform="rotate(-7 15 15.5)">
        <path
          d="M8.2 5.2h10.3l4.3 4.3v15.3l-1.9-1.2-1.9 1.2-1.9-1.2-1.9 1.2-1.9-1.2-1.9 1.2-1.9-1.2-1.9 1.2V6.5a1.3 1.3 0 0 1 1.3-1.3Z"
          fill="black"
          opacity=".18"
          transform="translate(.6 .8)"
        />
        <path
          d="M8.2 5.2h10.3l4.3 4.3v15.3l-1.9-1.2-1.9 1.2-1.9-1.2-1.9 1.2-1.9-1.2-1.9 1.2-1.9-1.2-1.9 1.2V6.5a1.3 1.3 0 0 1 1.3-1.3Z"
          fill="white"
        />
        <path
          d="M18.5 5.2v3.1a1.2 1.2 0 0 0 1.2 1.2h3.1Z"
          style="fill: color-mix(in oklab, var(--primary) 22%, white)"
        />
        <rect x="9.3" y="8.2" width="5.6" height="1.5" rx=".75" class="fill-primary" opacity=".35" />
        <rect x="9.3" y="11" width="8.4" height="1.5" rx=".75" class="fill-primary" opacity=".35" />
        <path
          d="M10 14.6h5.6M10 16.6h5.6M11.4 14.6c2.6 0 2.6 4.1 0 4.1h-.9l3.6 3.3"
          fill="none"
          class="stroke-primary"
          stroke-width="1.35"
          stroke-linecap="round"
          stroke-linejoin="round"
        />
      </g>
      <circle cx="23.2" cy="22.6" r="5.4" class="fill-chart-3" stroke="white" stroke-width="1.6" />
      <path
        d="m20.9 22.7 1.6 1.6 3-3.2"
        fill="none"
        stroke="white"
        stroke-width="1.7"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  @doc """
  The serial-number column: `sno_head/1` in the header row, `sno_cell/1` first
  in each body row. The number itself comes from a CSS counter (`.sno-cell` in
  `app.css`), so it stays right for streams, live inserts and filtering.
  """
  def sno_head(assigns) do
    ~H"""
    <SaladUI.Table.table_head class="sno-col w-12 font-normal text-tertiary-foreground">
      S.No
    </SaladUI.Table.table_head>
    """
  end

  def sno_cell(assigns) do
    ~H"""
    <SaladUI.Table.table_cell class="sno-cell w-12 tabular-nums text-muted-foreground">
    </SaladUI.Table.table_cell>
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
    attr :align, :string
    attr :class, :string
  end

  slot :action
  slot :foot

  def record_table(assigns) do
    ~H"""
    <div class="relative overflow-x-auto">
      <SaladUI.Table.table id={@id}>
        <SaladUI.Table.table_header>
          <SaladUI.Table.table_row>
            <.sno_head :if={@serial} />
            <SaladUI.Table.table_head
              :for={col <- @col}
              class={
                if(col[:align] == "right",
                  do: "text-right font-normal text-tertiary-foreground",
                  else: "font-normal text-tertiary-foreground"
                )
              }
            >
              {col[:label]}
            </SaladUI.Table.table_head>

            <SaladUI.Table.table_head
              :if={@action != []}
              class="w-24 text-right font-normal text-tertiary-foreground"
            >
              Actions
            </SaladUI.Table.table_head>
          </SaladUI.Table.table_row>
        </SaladUI.Table.table_header>

        <SaladUI.Table.table_body>
          <SaladUI.Table.table_row
            :for={row <- @rows}
            id={@row_id && @row_id.(row)}
            class={@row_class && @row_class.(row)}
          >
            <.sno_cell :if={@serial} />
            <SaladUI.Table.table_cell
              :for={col <- @col}
              class={
                Enum.join(
                  [col[:align] == "right" && "text-right whitespace-nowrap tabular-nums", col[:class]]
                  |> Enum.filter(& &1),
                  " "
                )
              }
            >
              {render_slot(col, row)}
            </SaladUI.Table.table_cell>

            <SaladUI.Table.table_cell :if={@action != []} class="text-right whitespace-nowrap">
              {render_slot(@action, row)}
            </SaladUI.Table.table_cell>
          </SaladUI.Table.table_row>
          {render_slot(@foot)}
        </SaladUI.Table.table_body>
      </SaladUI.Table.table>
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
    <div class={["space-y-1.5", @class]}>
      <%= if @type == "checkbox" do %>
        <label class="flex items-center gap-2 text-sm">
          <input type="hidden" name={@field.name} value="false" />
          <input
            type="checkbox"
            id={@field.id}
            name={@field.name}
            value="true"
            checked={@field.value in [true, "true"]}
            class="size-4 rounded border-input accent-primary"
            {@rest}
          /> {@label}
        </label>
      <% else %>
        <label for={@field.id} class="text-sm font-medium">{@label}</label>
        <%= cond do %>
          <% @type == "select" -> %>
            <.select_input
              id={@field.id}
              name={@field.name}
              value={@field.value}
              prompt={@prompt}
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
              class="flex min-h-20 w-full rounded-md border border-input bg-background px-3 py-2 text-sm placeholder:text-muted-foreground focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/50 focus-visible:outline-hidden"
              {@rest}
            >{Phoenix.HTML.Form.normalize_value("textarea", @field.value)}</textarea>
          <% true -> %>
            <input
              type={@type}
              id={@field.id}
              name={@field.name}
              value={Phoenix.HTML.Form.normalize_value(@type, @field.value)}
              class="flex h-9 w-full rounded-md border border-input bg-background px-3 py-1 text-sm placeholder:text-muted-foreground focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/50 focus-visible:outline-hidden"
              {@rest}
            />
        <% end %>
      <% end %>

      <p :if={@hint} class="text-xs text-tertiary-foreground">{@hint}</p>

      <p :for={error <- @errors} class="text-xs text-destructive">{error}</p>
    </div>
    """
  end

  @doc """
  A native `<select>`, styled to match SaladUI's input.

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
    <select
      id={@id}
      name={@name}
      class={[
        "flex h-10 w-full rounded-md border border-input bg-background px-3 py-2 text-sm",
        "focus-visible:outline-hidden focus-visible:border-ring focus-visible:ring-ring/50",
        "focus-visible:ring-[3px] disabled:cursor-not-allowed disabled:opacity-50",
        @class
      ]}
      {@rest}
    >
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

  SaladUI has no empty-state component, so this is a plain flat block built from
  the same tokens.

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
    <div class="flex flex-col items-center justify-center px-6 py-24 text-center">
      <span class="mb-5 flex size-12 items-center justify-center rounded-full bg-muted text-muted-foreground">
        <span class={[@icon, "size-6 bg-muted-foreground"]} />
      </span>

      <h2 class="text-sm font-medium">{@title}</h2>

      <p class="mt-1.5 text-sm text-muted-foreground">{@message}</p>

      <p :if={@inner_block != []} class="mt-4 max-w-md text-sm leading-relaxed text-muted-foreground">
        {render_slot(@inner_block)}
      </p>
    </div>
    """
  end

  @doc """
  Label/value rows, hairline separated — the About/Account pane treatment.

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
    <dl class={["divide-y divide-border border-y border-border tabular-nums", @class]}>
      <div
        :for={row <- @row}
        class="flex flex-col gap-1 py-3 sm:flex-row sm:items-baseline sm:gap-6"
      >
        <dt class="w-48 shrink-0 text-sm text-muted-foreground">{row.label}</dt>

        <dd class="min-w-0 text-sm">{render_slot(row)}</dd>
      </div>
    </dl>
    """
  end

  @doc """
  A flat section heading: a small label above a hairline rule.
  """
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :class, :any, default: nil

  def section_heading(assigns) do
    ~H"""
    <div class={["mb-4", @class]}>
      <h2 class="text-2xs font-semibold uppercase tracking-wider text-faint-foreground">
        {@title}
      </h2>

      <p :if={@description} class="mt-1 text-sm text-muted-foreground">{@description}</p>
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
