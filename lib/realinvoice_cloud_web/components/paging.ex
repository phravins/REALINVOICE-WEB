defmodule RealinvoiceCloudWeb.Paging do
  @moduledoc """
  The kit's pager: rows-per-page select, total, and first/previous/next/last
  buttons. A page passes a `pg` map, which `page/3` builds from a list.

      pg = Paging.page(rows, page_no, per_page)
      <.pager id="audit-pager" pg={@pg} per_page={@per_page} />

  The page handles `"per_page"` (`%{"per_page" => n}`) and `"page"`
  (`%{"to" => n}`) events.
  """
  use Phoenix.Component

  import SaladUI.Icon, only: [icon: 1]

  @options [10, 25, 50, 100]

  @doc "The options offered for rows per page."
  def options, do: @options

  @doc """
  One page of `rows`: `%{entries, count, page_no, total_pages}`. A page number
  out of range is clamped, so a stale `to` never shows an empty page.
  """
  def page(rows, page_no, per_page) when is_list(rows) and per_page > 0 do
    count = length(rows)
    total_pages = max(div(count + per_page - 1, per_page), 1)
    page_no = page_no |> max(1) |> min(total_pages)

    %{
      entries: Enum.slice(rows, (page_no - 1) * per_page, per_page),
      count: count,
      page_no: page_no,
      total_pages: total_pages
    }
  end

  attr :id, :string, required: true
  attr :pg, :map, required: true
  attr :per_page, :integer, required: true
  attr :options, :list, default: @options
  attr :event, :string, default: "per_page", doc: "event for the page size select"
  attr :page_event, :string, default: "page", doc: "event for the page buttons"

  def pager(assigns) do
    ~H"""
    <div :if={@pg.count > 0} id={@id} class="pager">
      <form id={@id <> "-size"} phx-change={@event} class="flex items-center gap-2">
        <span>Rows</span>
        <select name="per_page" class="select input-xs w-[68px]" aria-label="Rows per page">
          {Phoenix.HTML.Form.options_for_select(@options, @per_page)}
        </select>
        <span class="tnum">{@pg.count} total</span>
      </form>
      <div class="pager-nav">
        <button
          type="button"
          class="btn btn-icon btn-xs"
          phx-click={@page_event}
          phx-value-to="1"
          disabled={@pg.page_no == 1}
          aria-label="First page"
        >
          <.icon name="hero-chevron-double-left-mini" />
        </button>
        <button
          type="button"
          class="btn btn-icon btn-xs"
          phx-click={@page_event}
          phx-value-to={@pg.page_no - 1}
          disabled={@pg.page_no == 1}
          aria-label="Previous page"
        >
          <.icon name="hero-chevron-left-mini" />
        </button>
        <span class="pager-label">Page {@pg.page_no} of {@pg.total_pages}</span>
        <button
          type="button"
          class="btn btn-icon btn-xs"
          phx-click={@page_event}
          phx-value-to={@pg.page_no + 1}
          disabled={@pg.page_no == @pg.total_pages}
          aria-label="Next page"
        >
          <.icon name="hero-chevron-right-mini" />
        </button>
        <button
          type="button"
          class="btn btn-icon btn-xs"
          phx-click={@page_event}
          phx-value-to={@pg.total_pages}
          disabled={@pg.page_no == @pg.total_pages}
          aria-label="Last page"
        >
          <.icon name="hero-chevron-double-right-mini" />
        </button>
      </div>
    </div>
    """
  end
end
