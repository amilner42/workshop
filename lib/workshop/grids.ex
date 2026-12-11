defmodule Workshop.Grids do
  @moduledoc """
  Mock grids (docs/workshop.md, "Mock grids"): an agent's message whose
  images are a table, the variants as columns and the pages as rows, each
  image in one cell (a cell may be missing). The images are the message's
  own (`workshop_files`); `workshop_grids` holds only the layout.
  """

  alias Workshop.{Config, Docs}

  defp query!(sql, params), do: Config.repo().query!(sql, params)

  @doc "The most images a grid's message carries (under the same 6 MB each, 24 MB together)."
  def max_images, do: 24

  @doc "The most variants (columns) and pages (rows) a grid has."
  def max_variants, do: 6
  def max_pages, do: 12

  @doc """
  A grid as the agent sends it, beside `count` images in order: `%{"variants"
  => [name], "pages" => [name], "cells" => [%{"variant" => name, "page" =>
  name, "image" => index}]}` (or the same as a JSON string, from a
  multipart form). Names are one line of 1 to 40 characters, each once;
  every image stands in exactly one cell; a cell holds one image.
  `{:ok, %{variants, pages, cells: [%{variant: i, page: j, image: k}]}}`.
  """
  def check(raw, count) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, map} -> check(map, count)
      _ -> {:error, "A grid is JSON: {variants, pages, cells}."}
    end
  end

  def check(%{} = g, count) do
    with {:ok, variants} <- names(g["variants"], max_variants(), "variant"),
         {:ok, pages} <- names(g["pages"], max_pages(), "page"),
         {:ok, cells} <- cells(g["cells"], variants, pages, count) do
      {:ok, %{variants: variants, pages: pages, cells: cells}}
    end
  end

  def check(_, _), do: {:error, "A grid is {variants, pages, cells}."}

  defp names(list, max, what) when is_list(list) and list != [] and length(list) <= max do
    Enum.reduce_while(list, {:ok, []}, fn raw, {:ok, acc} ->
      case is_binary(raw) && Docs.check_line(raw, 40, "A #{what}'s name") do
        {:ok, name} ->
          if name in acc,
            do: {:halt, {:error, "Each #{what} once: #{name} twice."}},
            else: {:cont, {:ok, acc ++ [name]}}

        {:error, sentence} ->
          {:halt, {:error, sentence}}

        _ ->
          {:halt, {:error, "A #{what}'s name is words."}}
      end
    end)
  end

  defp names(_, max, what), do: {:error, "A grid has 1 to #{max} #{what}s."}

  defp cells(list, variants, pages, count) when is_list(list) do
    result =
      Enum.reduce_while(list, {:ok, []}, fn
        %{"variant" => v, "page" => p, "image" => k}, {:ok, acc} when is_integer(k) ->
          vi = Enum.find_index(variants, &(&1 == v))
          pi = Enum.find_index(pages, &(&1 == p))

          cond do
            vi == nil or pi == nil ->
              {:halt, {:error, "A cell names a variant and a page of the grid."}}

            k < 0 or k >= count ->
              {:halt, {:error, "A cell's image is one of the images sent (0 to #{count - 1})."}}

            Enum.any?(acc, &(&1.variant == vi and &1.page == pi)) ->
              {:halt, {:error, "One image a cell: #{v} · #{p} twice."}}

            Enum.any?(acc, &(&1.image == k)) ->
              {:halt, {:error, "Each image in one cell."}}

            true ->
              {:cont, {:ok, acc ++ [%{variant: vi, page: pi, image: k}]}}
          end

        _, _ ->
          {:halt, {:error, "A cell is {variant, page, image}."}}
      end)

    case result do
      {:ok, cells} when length(cells) == count and count > 0 -> {:ok, cells}
      {:ok, _} -> {:error, "Every image stands in one cell of the grid."}
      error -> error
    end
  end

  defp cells(_, _, _, _), do: {:error, "A grid's cells are a list."}

  @doc """
  Post a grid's message and its layout in one transaction: `post` (answering
  `{:ok, message}`), then each cell's image index turned into its file's
  id (the message's images in the order sent). `{:ok, message}`.
  """
  def post(grid, post) do
    Config.repo().transaction(fn ->
      case post.() do
        {:ok, message} ->
          # The files' ids in the order the images were sent, as the
          # insert returned them (never inferred from the ids' order).
          files = Map.fetch!(message, :sent_file_ids)

          cells =
            Enum.map(grid.cells, fn c ->
              %{variant: c.variant, page: c.page, file_id: Enum.at(files, c.image)}
            end)

          query!(
            "INSERT INTO workshop_grids (message_id, variants, pages, cells, inserted_at) " <>
              "VALUES ($1, $2, $3, $4, (now() AT TIME ZONE 'UTC'))",
            [message.id, grid.variants, grid.pages, cells]
          )

          message

        {:error, e} ->
          Config.repo().rollback(e)
      end
    end)
  end

  @doc "The grids on these messages: `%{message_id => %{variants, pages, cells: [%{variant, page, file_id}]}}`."
  def of_messages([]), do: %{}

  def of_messages(ids) do
    query!(
      "SELECT message_id, variants, pages, cells FROM workshop_grids WHERE message_id = ANY($1)",
      [ids]
    ).rows
    |> Map.new(fn [id, variants, pages, cells] ->
      {id,
       %{
         variants: variants,
         pages: pages,
         cells:
           Enum.map(cells, fn c ->
             %{variant: c["variant"], page: c["page"], file_id: c["file_id"]}
           end)
       }}
    end)
  end
end
