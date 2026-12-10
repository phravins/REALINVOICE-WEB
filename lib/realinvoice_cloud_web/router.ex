defmodule RealinvoiceCloudWeb.Router do
  use RealinvoiceCloudWeb, :router

  import RealinvoiceCloudWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {RealinvoiceCloudWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug RealinvoiceCloudWeb.Plugs.ContentSecurityPolicy
    plug :fetch_current_scope_for_user
  end

  # Desk sync. Authenticated per desk (token, then signature), rate limited,
  # HTTPS only in production — see RealinvoiceCloudWeb.Plugs.RequireSyncAuth.
  # The offline app's API: the browser's own session and CSRF token, answered
  # in JSON (401 when signed out, never a redirect). See docs/OFFLINE.md.
  pipeline :app_api do
    plug :accepts, ["json"]
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
    plug RealinvoiceCloudWeb.Plugs.RequireApiUser
  end

  pipeline :sync_api do
    plug :accepts, ["json"]
    plug RealinvoiceCloudWeb.Plugs.RequireSyncAuth
  end

  scope "/app/offline", RealinvoiceCloudWeb.Offline do
    pipe_through :app_api

    get "/session", OfflineApiController, :session
    get "/snapshot", OfflineApiController, :snapshot
    post "/push", OfflineApiController, :push
  end

  scope "/api/sync", RealinvoiceCloudWeb.Api do
    pipe_through :sync_api

    post "/ingest", SyncIngestController, :create
    get "/pull", SyncPullController, :index

    # Two-way sync in the desktop app's own format (docs/SYNC_PROTOCOL.md, v2).
    post "/v2", SyncV2Controller, :push
    post "/v2/pull", SyncV2Controller, :pull
  end

  if Application.compile_env(:realinvoice_cloud, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: RealinvoiceCloudWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  # Downloads: each controller also checks the role's permission.
  scope "/", RealinvoiceCloudWeb do
    pipe_through [:browser, :require_authenticated_user]

    get "/invoices/:id/print", Documents.InvoiceExportController, :print
    get "/invoices/:id/download", Documents.InvoiceExportController, :download
    get "/attachments/:id", Documents.AttachmentController, :show
    get "/receipts/:id/print", Documents.ReceiptVoucherController, :print
    get "/gst/gstr1.csv", Exports.Gstr1ExportController, :gstr1
    get "/exports/backup.zip", Exports.RegisterExportController, :backup
    get "/exports/all.zip", Exports.RegisterExportController, :all
    get "/exports/:register", Exports.RegisterExportController, :register

    post "/users/update-password", UserSessionController, :update_password

    # People's uploads (profile photos). Behind the login rather than served as
    # static files, and with headers that keep a browser from ever running one
    # as a page — see RealinvoiceCloudWeb.Plugs.ServeUploads.
    forward "/uploads", Plugs.ServeUploads
  end

  # Every screen. Each LiveView also requires the permission it needs.
  scope "/", RealinvoiceCloudWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{RealinvoiceCloudWeb.UserAuth, :require_authenticated}] do
      live "/", DashboardLive, :dashboard

      live "/invoices", Sales.InvoiceLive.Index, :index
      live "/invoices/new", Sales.InvoiceLive.New, :new
      live "/invoices/:id/edit", Sales.InvoiceLive.New, :edit
      live "/invoices/:id", Sales.InvoiceLive.Show, :show
      live "/receipts", Sales.ReceiptLive.Index, :index
      live "/receipts/new", Sales.ReceiptLive.New, :new
      live "/customers", Sales.CustomerLive.Index, :index
      live "/customers/new", Sales.CustomerLive.Form, :new
      live "/customers/duplicates", Sales.CustomerLive.Duplicates, :index
      live "/customers/:id", Sales.CustomerLive.Show, :show
      live "/customers/:id/edit", Sales.CustomerLive.Form, :edit

      live "/bills", Purchases.BillLive.Index, :index
      live "/bills/new", Purchases.BillLive.Form, :new
      live "/bills/:id/edit", Purchases.BillLive.Form, :edit
      live "/bills/:id", Purchases.BillLive.Show, :show
      live "/payments", Purchases.PaymentLive.Index, :index
      live "/payments/new", Purchases.PaymentLive.New, :new
      live "/vendors", Purchases.VendorLive.Index, :index
      live "/vendors/new", Purchases.VendorLive.Form, :new
      live "/vendors/:id/edit", Purchases.VendorLive.Form, :edit
      live "/categories", Purchases.CategoryLive, :index

      live "/items", Catalogue.ItemLive.Index, :index
      live "/items/new", Catalogue.ItemLive.Form, :new
      live "/items/:id/edit", Catalogue.ItemLive.Form, :edit

      live "/reports", Reports.ReportsLive, :index
      live "/gst", Gst.GstLive, :index
      live "/gst/gstr1", Gst.Gstr1Live, :index

      live "/nodes", Connectivity.NodeLive.Index, :index

      live "/profile", ProfileLive, :show
      live "/profile/edit", ProfileLive, :edit

      live "/settings", SettingsLive, :settings
      live "/settings/company", Settings.CompanyLive, :edit
      live "/settings/numbering", Settings.NumberingLive, :edit
      live "/settings/periods", Settings.PeriodsLive, :edit
      live "/settings/users", Settings.UsersLive, :index
      live "/settings/audit", Settings.AuditLive, :index
      live "/settings/backup", Settings.BackupLive, :index

      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
    end
  end

  # Signing in. There is no self-service registration: the owner adds people
  # under Settings → Users & roles.
  scope "/", RealinvoiceCloudWeb do
    pipe_through [:browser]

    live_session :current_user,
      on_mount: [{RealinvoiceCloudWeb.UserAuth, :mount_current_scope}] do
      live "/users/log-in", UserLive.Login, :new
      live "/users/forgot-password", UserLive.ForgotPassword, :new
      live "/terms", LegalLive, :terms
      live "/privacy", LegalLive, :privacy
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create

    # The offline app's shell. Holds no data, so it needs no login; see
    # RealinvoiceCloudWeb.Offline.OfflineController.
    get "/offline", Offline.OfflineController, :show
    delete "/users/log-out", UserSessionController, :delete
  end
end
