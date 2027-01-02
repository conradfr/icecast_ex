defmodule Icecast.MetaParser do
  @moduledoc false

  # key='value' up to the closing "';" (or the end), or key=value up to the next ";"
  #
  # A quoted value can contain ";": "A; B - C", html entities ("&#1057;&#1040;", "Tom &amp; Jerry")...
  # Without its closing quote (cut metadata), it falls into the second case.
  #
  # No unicode option: the encoding is not known, it can be latin1.
  @pair_regex ~r/(?:^|;)([^=;]*)=(?:'(.*?)'(?=;|$)|([^;]*))/s

  @doc """
  Turn a raw metadata block into a map.

  What is not a key/value pair is dropped rather than raising, so a single malformed field can't lose
  the whole reading.
  """
  @spec parse(binary) :: %{optional(binary) => binary}
  def parse(meta) when is_binary(meta) do
    meta = String.trim_trailing(meta, <<0>>)

    @pair_regex
    |> Regex.scan(meta, capture: :all_but_first)
    |> Map.new(fn
      [key, quoted] -> {key, String.trim(quoted, "'")}
      [key, _quoted, value] -> {key, String.trim(value, "'")}
    end)
  end
end
