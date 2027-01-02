if Code.ensure_loaded?(Req) do
  defmodule Icecast.Adapter.Req do
    @moduledoc """
    Req adapter

    A Finch instance can be configured, either by its name or with the Req `:finch` options.

    ```elixir
    config :icecast, finch: name_of_instance
    config :icecast, finch: [name: name_of_instance, pool_timeout: 10_000]
    ```

    It can also be given at call time, which takes precedence over the configuration:

    ```elixir
    Icecast.read_meta(url, [finch: name_of_instance], Icecast.Adapter.Req)
    ```

    When a Finch instance is used, the connection options (timeout, protocols, transport options) are the
    ones of its pools: `:connect_options` can't be set together with `:finch`.

    `pool_timeout: 5000` is set as default for the Finch instance.

    Icy metadata is an HTTP/1.x convention, so `protocols: [:http1]` is set as default (although it's also currently the default in Finch)

    ### Default options

    ```elixir
    [
      headers: [{"Icy-Metadata", "1"}],
      user_agent: "icecast_ex/{version}",
      redirect: true,
      max_redirects: 5,
      retry: false,
      decode_body: false,
      cache: false,
      receive_timeout: 5000,
      request_timeout: 15_000
    ]
    ```

    `receive_timeout` is the maximum wait between two chunks, `request_timeout` the maximum time for the whole response.

    Some servers refuse the default user agent of Req, hence our own `user_agent`.

    ```elixir
    # Only used when no :finch instance is configured
    [
      timeout: 5000,
      protocols: [:http1]
    ]
    ```

    """

    alias Icecast.{Meta, MetaParser}

    @behaviour Icecast.Adapter

    @timeout 5_000
    @request_timeout 15_000

    # the one of Req ("req/0.7.0") gets a 403 from some servers (SomaFM)
    @user_agent "icecast_ex/#{Mix.Project.config()[:version]}"

    @default_opts [
      headers: [{"Icy-Metadata", "1"}],
      user_agent: @user_agent,
      redirect: true,
      max_redirects: 5,
      retry: false,
      decode_body: false,
      cache: false,
      receive_timeout: @timeout,
      # `receive_timeout` only limits the wait between two chunks, this limits the whole response.
      request_timeout: @request_timeout
    ]

    # Only used when no :finch instance is configured. Note that Req raises if
    # :finch and :connect_options are both set: when a dedicated Finch instance is
    # used, these belong to its own :conn_opts instead.
    @default_connect_options [
      timeout: @timeout,
      # Icy metadata is an HTTP/1.x convention.
      protocols: [:http1]
      #      transport_opts: [verify: :verify_none]
    ]

    @impl true
    def read_meta(url, adapter_opts \\ []) do
      opts =
        @default_opts
        |> Keyword.merge(finch_opts())
        |> merge_adapter_opts(adapter_opts)
        |> Keyword.put(:into, &collect/2)

      case Req.get(url, opts) do
        # refused by the server, its body is not a stream
        {:ok, %Req.Response{status: status}} when status >= 400 ->
          {:error, {:status, status}}

        {:ok, %Req.Response{private: %{shoutcast: acc}}} ->
          build_meta(acc)

        # no `icy-metaint` header, we stopped on the first chunk
        {:ok, %Req.Response{}} ->
          {:error, nil}

        {:error, exception} ->
          {:error, exception}
      end
    rescue
      e ->
        {:error, e}
    end

    defp merge_adapter_opts(opts, adapter_opts) do
      # a Finch instance given at call time replaces the configured one, or our default connect options
      {opts, adapter_opts} =
        case Keyword.pop(adapter_opts, :finch) do
          {nil, adapter_opts} ->
            {opts, adapter_opts}

          {finch, adapter_opts} ->
            {opts |> Keyword.delete(:connect_options) |> Keyword.put(:finch, finch_options(finch)),
             adapter_opts}
        end

      merged = Keyword.merge(opts, adapter_opts)

      case {Keyword.get(opts, :connect_options), Keyword.get(adapter_opts, :connect_options)} do
        {ours, theirs} when is_list(ours) and is_list(theirs) ->
          Keyword.put(merged, :connect_options, Keyword.merge(ours, theirs))

        _ ->
          merged
      end
    end

    # A dedicated Finch instance keeps the (many, short-lived, one-per-host) pools
    # these stream reads create out of the instance the rest of the app uses.
    defp finch_opts() do
      case Application.get_env(:icecast, :finch) do
        nil -> [connect_options: @default_connect_options]
        finch -> [finch: finch_options(finch)]
      end
    end

    # Req (>= 0.7) takes the name of the instance and the pool timeout inside the `:finch` option,
    # setting them as `finch: name` and `pool_timeout: value` is deprecated and warns at each request.
    defp finch_options(name) when is_atom(name), do: [name: name, pool_timeout: @timeout]

    defp finch_options(options) when is_list(options),
      do: Keyword.merge([pool_timeout: @timeout], options)

    # ----- body collector -----

    # Runs in the calling process, for each body chunk, until we halt.
    defp collect({:data, data}, {req, resp}) do
      case Req.Response.get_private(resp, :shoutcast) do
        nil ->
          case get_offset(resp) do
            nil -> {:halt, {req, resp}}
            offset -> accumulate(new_acc(offset, req), data, req, resp)
          end

        acc ->
          accumulate(acc, data, req, resp)
      end
    end

    defp new_acc(offset, req) do
      %{
        offset: offset,
        location: URI.to_string(req.url),
        chunks: [],
        size: 0,
        # the smallest amount of bytes we know we need: the audio data plus the
        # metadata length byte. Refined once we can read that byte.
        needed: offset + 1,
        length: nil
      }
    end

    defp accumulate(acc, data, req, resp) do
      acc =
        %{acc | chunks: [data | acc.chunks], size: acc.size + byte_size(data)}
        |> resolve_length()

      resp = Req.Response.put_private(resp, :shoutcast, acc)

      if acc.size >= acc.needed do
        {:halt, {req, resp}}
      else
        {:cont, {req, resp}}
      end
    end

    # The `length` byte equals the metadata length / 16, so as soon as we have read
    # it we know exactly where the metadata block ends.
    defp resolve_length(%{length: nil, offset: offset, size: size} = acc) when size > offset do
      <<_::binary-size(^offset), l, _::binary>> = data(acc)
      %{acc | length: l * 16, needed: offset + 1 + l * 16}
    end

    defp resolve_length(acc), do: acc

    defp data(%{chunks: chunks}), do: chunks |> Enum.reverse() |> IO.iodata_to_binary()

    # ----- meta building -----

    defp build_meta(%{length: nil}), do: {:error, nil}

    defp build_meta(%{offset: offset, length: length, location: location} = acc) do
      case data(acc) do
        <<_::binary-size(^offset), _length_byte, meta::binary-size(^length), _::binary>> ->
          {:ok,
           %Meta{
             data: MetaParser.parse(meta),
             offset: offset,
             length: length,
             raw: meta,
             string: String.trim(meta, <<0>>),
             location: location
           }}

        # stream ended before the whole metadata block was sent
        _e ->
          {:error, nil}
      end
    end

    # Get the byte offset from the `icy-metaint` header.
    defp get_offset(resp) do
      case Req.Response.get_header(resp, "icy-metaint") do
        [metaint | _] ->
          case Integer.parse(metaint) do
            {offset, _} when offset > 0 -> offset
            _ -> nil
          end

        _ ->
          nil
      end
    end
  end
end
