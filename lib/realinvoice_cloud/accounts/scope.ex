defmodule RealinvoiceCloud.Accounts.Scope do
  @moduledoc """
  Who is acting, passed to every context function that writes.

  Carries the signed-in user plus where the request came from (IP and user
  agent), so the audit trail can record both without each caller passing them.
  """

  alias RealinvoiceCloud.Accounts.User

  defstruct user: nil, ip: nil, user_agent: nil

  @doc "Creates a scope for the given user, or `nil` without one."
  def for_user(user, meta \\ [])

  def for_user(%User{} = user, meta) do
    %__MODULE__{user: user, ip: meta[:ip], user_agent: meta[:user_agent]}
  end

  def for_user(nil, _meta), do: nil
end
