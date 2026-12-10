defmodule RealinvoiceCloudWeb.Offline.OfflineHTML do
  @moduledoc """
  The offline shell: the TransAcct app shell (sidebar, top bar, panel) with
  an empty panel that `assets/js/offline.js` draws into. Only `theme.js` and
  `offline.js` load — not `app.js`, whose LiveView socket has nothing to talk
  to here.
  """
  use RealinvoiceCloudWeb, :html

  @nav [
    {"invoices", "Invoices", "hero-document-text"},
    {"receipts", "Receipts (money in)", "hero-arrow-down-left"},
    {"customers", "Customers", "hero-users"},
    {"items", "Items & services", "hero-cube"},
    {"bills", "Purchase bills", "hero-inbox-arrow-down"},
    {"payments", "Payments (money out)", "hero-arrow-up-right"},
    {"vendors", "Vendors", "hero-building-storefront"},
    {"issues", "Waiting to send", "hero-arrow-path"}
  ]

  defp nav, do: @nav

  def show(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="referrer" content="same-origin" />
        <title>Offline · RealInvoice</title>
        <link rel="icon" type="image/svg+xml" href={~p"/images/realinvoice-mark.svg"} />
        <link rel="manifest" href={~p"/manifest.webmanifest"} />
        <meta name="theme-color" content="#fdfcfa" media="(prefers-color-scheme: light)" />
        <meta name="theme-color" content="#141414" media="(prefers-color-scheme: dark)" />
        <link rel="stylesheet" href={~p"/assets/css/app.css"} />
        <script type="text/javascript" src={~p"/assets/js/theme.js"}>
        </script>
        <script defer type="text/javascript" src={~p"/assets/js/offline.js"}>
        </script>
      </head>
      <body class="bg-background text-foreground antialiased">
        <div id="app-shell" class="app-shell" data-offline-shell>
          <aside id="main-sidebar" class="sidebar" aria-label="Sidebar">
            <div class="flex items-center gap-2 px-2 py-2">
              <img src={~p"/images/realinvoice-mark.svg"} alt="" class="size-6" />
              <span class="truncate text-sm font-semibold">RealInvoice</span>
            </div>
            <nav id="app-nav" aria-label="Main navigation" class="min-h-0 flex-1 overflow-y-auto">
              <div class="h-2"></div>
              <a
                :for={{key, label, icon} <- nav()}
                id={"nav-#{key}"}
                href={"#/" <> key}
                class="nav-item"
                data-nav={key}
              >
                <.icon name={icon} class="nav-icon" />
                <span class="truncate">{label}</span>
                <span class="pill ml-auto hidden" data-count={key}></span>
              </a>
            </nav>
            <div class="px-2 py-2 text-xs text-ink-3" id="offline-user"></div>
          </aside>
          <div class="sidebar-scrim" data-close-sidebar aria-hidden="true"></div>

          <div class="main-col">
            <header class="topbar">
              <button
                type="button"
                id="sidebar-toggle"
                class="btn btn-icon lg:hidden"
                aria-label="Open menu"
                data-open-sidebar
              >
                <.icon name="hero-bars-3" class="size-5" />
              </button>
              <div class="topbar-title">
                <div class="min-w-0">
                  <div class="flex min-w-0 items-center gap-2">
                    <h1 id="offline-title">RealInvoice</h1>
                    <span id="offline-count" class="pill hidden"></span>
                  </div>
                  <p id="offline-status" class="truncate text-xs text-ink-3" aria-live="polite">
                    Working offline
                  </p>
                </div>
              </div>
              <div class="topbar-actions">
                <a id="offline-online-link" href="/" class="btn btn-sm hidden">
                  Open the full app
                </a>
                <button
                  type="button"
                  id="theme-toggle"
                  class="btn btn-icon"
                  data-phx-theme="toggle"
                  aria-label="Toggle light or dark theme"
                  title="Toggle light or dark theme"
                >
                  <.icon name="hero-sun" class="size-4 dark:hidden" />
                  <.icon name="hero-moon" class="hidden size-4 dark:block" />
                </button>
              </div>
            </header>

            <main id="main" class="panel">
              <div id="offline-app" class="panel-body">
                <p class="text-sm text-ink-3">Opening your offline copy…</p>
              </div>
            </main>
          </div>
        </div>
        <noscript>RealInvoice needs JavaScript to work offline.</noscript>
      </body>
    </html>
    """
  end
end
