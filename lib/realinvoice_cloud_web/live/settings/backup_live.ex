defmodule RealinvoiceCloudWeb.Settings.BackupLive do
  @moduledoc "The owner's full data export, and how to take a restorable database backup."
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :backup}}

  alias RealinvoiceCloud.Exports.Backup
  alias RealinvoiceCloudWeb.SettingsShell

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Backup")}

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :tables, Backup.tables())

    ~H"""
    <SettingsShell.shell flash={@flash} current_scope={@current_scope} tab={:backup}>
      <section class="mb-10">
        <.section_heading
          title="Download all data"
          description="Every business record as CSV, plus purchase-bill attachments, in one ZIP. Passwords, session tokens and desk credentials are never included."
        />
        <a id="download-backup" href={~p"/exports/backup.zip"}>
          <.button><.icon name="hero-archive-box-arrow-down" class="mr-1.5 size-4" /> Download backup</.button>
        </a>
        
        <p class="mt-3 text-xs text-tertiary-foreground">
          Includes: {Enum.join(@tables, ", ")}. Each download is recorded in the audit log.
        </p>
      </section>
      
      <section>
        <.section_heading
          title="Restorable backups"
          description="The ZIP is a portable copy. For a backup you can restore the whole system from, have your server run pg_dump on a schedule and keep the files off the server."
        />
        <div class="space-y-1 overflow-x-auto rounded-md bg-muted p-3 font-mono text-xs">
          <p>pg_dump --format=custom --file=realinvoice-$(date +%F).dump "$DATABASE_URL"</p>
          
          <p>pg_restore --clean --dbname="$DATABASE_URL" realinvoice-YYYY-MM-DD.dump</p>
        </div>
        
        <p class="mt-2 text-xs text-tertiary-foreground">
          Also copy the attachments folder (PRIVATE_UPLOADS_DIR) alongside the dump.
        </p>
      </section>
    </SettingsShell.shell>
    """
  end
end
