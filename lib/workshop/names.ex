defmodule Workshop.Names do
  @moduledoc """
  Names no account should be allowed to take (docs/workshop.md, "Names").

  In a thread the AGENT chip comes only from a message's author kind,
  never from a name, and every person's name wears the role they wrote
  in. Still, an account called "agent" or "admin" reads as a voice of the
  app's. Usernames are the host's: the host's username rule should refuse
  these (and its own app's name), compared after folding case,
  separators, invisible characters and lookalike letters.

  `reserved?/1` is a minimal check (Unicode compatibility normalisation,
  lowercase, everything but letters and digits dropped, then the voice
  alone or with one of `affixes/0` before or after it). A host with a
  stronger folding of lookalikes should use `reserved/0` with its own.
  """

  @voices ~w(agent claude system admin support moderator)
  @affixes ["", "the", "team", "official", "staff", "hq", "bot"]

  @doc "The names that speak for the app: the agent, the model behind it, its staff."
  def reserved, do: @voices

  @doc "Words that, beside a reserved name, still read as it (\"the_agent\", \"admin_team\")."
  def affixes, do: @affixes

  @doc "Whether a username is a reserved name or close enough to pass for one."
  def reserved?(name) when is_binary(name) do
    folded =
      name
      |> :unicode.characters_to_nfkc_binary()
      |> String.downcase()
      |> String.replace(~r/[^\p{L}\p{N}]/u, "")

    folded != "" and
      Enum.any?(@voices, fn voice ->
        Enum.any?(@affixes, fn affix -> folded in [affix <> voice, voice <> affix] end)
      end)
  end

  def reserved?(_), do: false
end
