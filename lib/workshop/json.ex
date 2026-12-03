defmodule Workshop.Json do
  @moduledoc """
  The JSON every Workshop door speaks (docs/workshop.md, "The API"):

      {"ok": true, ...fields}
      {"ok": false, "error": {"code": "...", "message": "..."}}

  A refusal that will pass with time (429) adds `retry_after_s` to the
  error. Objects keep the order their fields are written in, so an answer
  reads the same whichever node wrote it.

  An error is one of:

      {:not_found, message}                     404, code "not_found"
      {:invalid, code, message}                 422
      {:conflict, code, message}                409
      {:limited, code, message, retry_after_s}  429
      {:forbidden, code, message}               403: an agent at a door its kind
                                                may not use, or in a thread that
                                                is another agent's (never a
                                                stranger: they are told 404)
      {:conflict, code, message, fields}        409, with more fields in the error
                                                (a dispute already open: its thread_id)
      {:withheld, status, message, truths}      410 or 422, code "withheld": the
                                                truths named, `{id, state,
                                                replaced_by}` each, never their words
  """

  @doc "An object whose keys keep this order."
  def object(fields), do: %Jason.OrderedObject{values: fields}

  @doc "A success envelope: `ok` plus the handler's own fields, as JSON text."
  def ok(fields), do: Jason.encode!(object([{"ok", true} | fields]))

  @doc "The refusal a validating handler returns."
  def invalid(message), do: {:invalid, "validation_failed", message}

  def status({:not_found, _}), do: 404
  def status({:invalid, _, _}), do: 422
  def status({:conflict, _, _}), do: 409
  def status({:conflict, _, _, _}), do: 409
  def status({:withheld, status, _, _}), do: status
  def status({:limited, _, _, _}), do: 429
  def status({:forbidden, _, _}), do: 403

  def code({:not_found, _}), do: "not_found"
  def code({:invalid, code, _}), do: code
  def code({:conflict, code, _}), do: code
  def code({:conflict, code, _, _}), do: code
  def code({:withheld, _, _, _}), do: "withheld"
  def code({:limited, code, _, _}), do: code
  def code({:forbidden, code, _}), do: code

  def message({:not_found, m}), do: m
  def message({:invalid, _, m}), do: m
  def message({:conflict, _, m}), do: m
  def message({:conflict, _, m, _}), do: m
  def message({:withheld, _, m, _}), do: m
  def message({:limited, _, m, _}), do: m
  def message({:forbidden, _, m}), do: m

  @doc "How long until the same request could work, where the error says."
  def retry_after_s({:limited, _, _, s}), do: s
  def retry_after_s(_), do: nil

  @doc "The status and the body for a failure."
  def error(err) do
    retry =
      case retry_after_s(err) do
        nil -> []
        s -> [{"retry_after_s", s}]
      end

    body =
      object([
        {"ok", false},
        {"error", object([{"code", code(err)}, {"message", message(err)} | retry ++ extra(err)])}
      ])

    {status(err), Jason.encode!(body)}
  end

  defp extra({:conflict, _, _, fields}), do: fields

  defp extra({:withheld, _, _, truths}) do
    [
      {"truths",
       Enum.map(truths, fn t ->
         object([{"id", t.id}, {"state", t.state}, {"replaced_by", t.replaced_by}])
       end)}
    ]
  end

  defp extra(_), do: []

  @doc "A JSON-encoded payload as plain maps (what a broadcast carries)."
  def plain(term), do: term |> Jason.encode!() |> Jason.decode!()
end
