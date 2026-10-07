defmodule RealinvoiceCloud.Audit do
  @moduledoc """
  The audit trail: who did what, to which record, from where, and when.

  Every office write records an event **inside the same transaction** as the
  write, so a change can never land without its entry (or the other way round).
  Secrets are redacted before anything is stored.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Accounts.Scope
  alias RealinvoiceCloud.Audit.Event
  alias RealinvoiceCloud.Repo

  @redacted ~w(password hashed_password token token_hash signing_secret signing_secret_encrypted
               previous_token_hash previous_signing_secret_encrypted secret)

  @doc """
  Records an event.

    * `actor` — a `%Scope{}`, `{:node, node}` for a billing desk, or `:system`
    * `action` — a dotted verb, e.g. `"invoice.cancel"`
    * `entity` — a struct with an `:id`, `{type, id}`, or `nil`
    * `opts` — `:summary` (one line a person reads) and `:changes` (a map)
  """
  def record(actor, action, entity \\ nil, opts \\ []) do
    {entity_type, entity_id} = entity_ref(entity)

    %Event{}
    |> Ecto.Changeset.change(
      actor_label(actor)
      |> Map.merge(%{
        action: action,
        entity_type: entity_type,
        entity_id: entity_id,
        summary: opts[:summary] |> to_string_or_nil() |> truncate(255),
        changes: opts |> Keyword.get(:changes, %{}) |> redact() |> jsonable()
      })
    )
    |> Repo.insert()
  end

  @doc "Like `record/4` but raises — for use inside a transaction."
  def record!(actor, action, entity \\ nil, opts \\ []) do
    {:ok, event} = record(actor, action, entity, opts)
    event
  end

  @doc """
  The changed fields of a changeset as `%{field => [before, after]}`, ready to
  pass as `:changes`. Associations are left out.
  """
  def diff(%Ecto.Changeset{data: data, changes: changes}) do
    changes
    |> Enum.reject(fn {_field, value} -> is_struct(value, Ecto.Changeset) or is_list(value) end)
    |> Map.new(fn {field, value} -> {field, [Map.get(data, field), value]} end)
  end

  @doc """
  Lists events newest first. Filters: `:action` (prefix), `:actor` (label
  contains), `:entity_type`, `:from`, `:to` (dates). At most `:limit` (200).
  """
  def list_events(filters \\ %{}) do
    limit = min(Map.get(filters, :limit, 200), 500)

    Event
    |> filter(filters)
    |> order_by([e], desc: e.inserted_at, desc: e.id)
    |> limit(^limit)
    |> Repo.all()
  end

  defp filter(query, filters) do
    Enum.reduce(filters, query, fn
      {_key, value}, query when value in [nil, ""] ->
        query

      {:action, value}, query ->
        where(query, [e], like(e.action, ^(escape_like(value) <> "%")))

      {:actor, value}, query ->
        where(query, [e], ilike(e.actor_label, ^("%" <> escape_like(value) <> "%")))

      {:entity_type, value}, query ->
        where(query, [e], e.entity_type == ^value)

      {:from, %Date{} = date}, query ->
        where(query, [e], e.inserted_at >= ^DateTime.new!(date, ~T[00:00:00]))

      {:to, %Date{} = date}, query ->
        where(query, [e], e.inserted_at < ^DateTime.new!(Date.add(date, 1), ~T[00:00:00]))

      _other, query ->
        query
    end)
  end

  defp actor_label(%Scope{user: user} = scope) do
    %{
      actor_id: user && user.id,
      actor_label: (user && user.email) || "unknown",
      ip: scope.ip,
      user_agent: truncate(scope.user_agent, 255)
    }
  end

  defp actor_label({:node, node}),
    do: %{actor_id: nil, actor_label: "desk:#{node.name}", ip: nil, user_agent: nil}

  defp actor_label({:node, node, ip}),
    do: %{actor_id: nil, actor_label: "desk:#{node.name}", ip: ip, user_agent: nil}

  defp actor_label(:system), do: %{actor_id: nil, actor_label: "system", ip: nil, user_agent: nil}

  defp actor_label(label) when is_binary(label),
    do: %{actor_id: nil, actor_label: label, ip: nil, user_agent: nil}

  defp entity_ref(nil), do: {nil, nil}
  defp entity_ref({type, id}), do: {to_string(type), to_string(id)}

  defp entity_ref(%module{id: id}) do
    type = module |> Module.split() |> List.last() |> Macro.underscore()
    {type, to_string(id)}
  end

  defp redact(changes) when is_map(changes) do
    Map.new(changes, fn {key, value} ->
      if to_string(key) in @redacted, do: {key, "[redacted]"}, else: {key, redact(value)}
    end)
  end

  defp redact(value), do: value

  defp jsonable(%Decimal{} = d), do: Decimal.to_string(d, :normal)
  defp jsonable(%Date{} = d), do: Date.to_iso8601(d)
  defp jsonable(%DateTime{} = d), do: DateTime.to_iso8601(d)
  defp jsonable(%NaiveDateTime{} = d), do: NaiveDateTime.to_iso8601(d)
  defp jsonable(%_{} = struct), do: inspect(struct)

  defp jsonable(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), jsonable(v)} end)

  defp jsonable(list) when is_list(list), do: Enum.map(list, &jsonable/1)
  defp jsonable(value), do: value

  defp to_string_or_nil(nil), do: nil
  defp to_string_or_nil(value), do: to_string(value)

  defp truncate(nil, _), do: nil
  defp truncate(value, max), do: String.slice(value, 0, max)

  defp escape_like(value) do
    value
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end
end
