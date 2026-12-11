defmodule RealinvoiceCloud.Repo.Migrations.PauseADeskWithoutRevokingIt do
  @moduledoc """
  Lets the office stop a desk syncing without taking its credentials away.

  Revoking already exists and is the wrong tool for this: it is a security
  action, it kills the token, and getting the desk back means rotating and
  re-registering it. "Stop sending for now" — a counter being rebuilt, a till
  that is double-posting, a shop closed for the season — needs to be reversible
  with one switch and no new credential.

  Deliberately a separate column from `status` rather than a third status.
  Paused and revoked are independent: a desk can be revoked while paused, and
  un-pausing it must not quietly put a revoked desk back into service.
  """
  use Ecto.Migration

  def change do
    alter table(:nodes) do
      add :sync_paused, :boolean, null: false, default: false
      add :sync_paused_at, :utc_datetime
    end
  end
end
