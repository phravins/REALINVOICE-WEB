defmodule RealinvoiceCloudWeb.Banner do
  @moduledoc """
  A profile banner generated for each person: a mountain landscape drawn from
  their user id and a seed.

  Nothing is stored. The same (id, seed) always draws the same picture, so the
  banner is stable across visits and devices, and "Shuffle banner" only has to
  bump the seed (`Accounts.shuffle_banner/1`).

  The output is built from numbers alone — no name, email or other user text
  goes into it — which is what makes it safe to inline as raw SVG.

  How it is drawn: a sky gradient, a soft sun, then four ridgelines from far to
  near. Each ridge is a few sine waves with random phase plus fine jitter, so
  far ranges read as jagged peaks and near ones as rolling hills. Colour comes
  from one hue per banner: far ridges are light and hazy, near ones darker and
  richer, which is what gives the picture its depth.
  """

  @width 1200
  @height 260
  @step 16

  @doc """
  The banner for a user, as an SVG string.
  """
  def svg(%{id: id} = user), do: svg(id, Map.get(user, :banner_seed) || 0)

  # Integers only: the result is inlined with `raw`, and these two are the only
  # values interpolated into it, so a string here would be markup injection.
  def svg(id, seed) when is_integer(id) and is_integer(seed) do
    {hue, rand} = setup(id, seed)
    {sun, rand} = sun(rand, hue)
    {ridges, _rand} = ridges(rand, hue)

    [
      ~s|<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{@width} #{@height}" |,
      ~s|preserveAspectRatio="xMidYMid slice" role="img" aria-hidden="true" |,
      ~s|class="block size-full">|,
      ~s|<defs><linearGradient id="sky-#{id}-#{seed}" x1="0" y1="0" x2="0" y2="1">|,
      ~s|<stop offset="0" stop-color="#{hsl(hue, 48, 70)}"/>|,
      ~s|<stop offset="1" stop-color="#{hsl(hue + 28, 62, 92)}"/>|,
      ~s|</linearGradient></defs>|,
      ~s|<rect width="#{@width}" height="#{@height}" fill="url(#sky-#{id}-#{seed})"/>|,
      sun,
      ridges,
      "</svg>"
    ]
    |> IO.iodata_to_binary()
  end

  @doc """
  The colour that goes with a user's banner — used for their initials avatar so
  the two read as a set.
  """
  def accent(%{id: id} = user) do
    {hue, _rand} = setup(id, Map.get(user, :banner_seed) || 0)
    hsl(hue, 42, 40)
  end

  # One hash gives the hue and seeds the generator, so every number in the
  # picture follows from (id, seed) and nothing else.
  defp setup(id, seed) do
    hash = :erlang.phash2({:realinvoice_banner, id, seed})

    rand =
      :rand.seed_s(:exsss, {hash + 1, rem(hash * 7, 1_000_003) + 1, rem(hash * 31, 999_983) + 1})

    {rem(hash, 360), rand}
  end

  defp sun(rand, hue) do
    {x, rand} = between(rand, 0.15, 0.85)
    {y, rand} = between(rand, 0.18, 0.42)
    {r, rand} = between(rand, 18, 30)

    svg =
      ~s|<circle cx="#{fmt(x * @width)}" cy="#{fmt(y * @height)}" r="#{fmt(r)}" | <>
        ~s|fill="#{hsl(hue + 40, 85, 97)}" opacity="0.9"/>|

    {svg, rand}
  end

  # Far to near: higher and lighter at the back, lower, darker and gentler at
  # the front.
  # `peak` mixes in a ridged wave (1 - |sin|), which is what turns a rolling
  # line into a range of sharp summits; only the far layers get much of it.
  @layers [
    %{base: 0.58, height: 0.46, jag: 0.030, peak: 0.55, light: 76, sat: 22, opacity: 0.85},
    %{base: 0.68, height: 0.32, jag: 0.022, peak: 0.35, light: 58, sat: 26, opacity: 0.93},
    %{base: 0.78, height: 0.18, jag: 0.012, peak: 0.12, light: 40, sat: 30, opacity: 1.0},
    %{base: 0.89, height: 0.09, jag: 0.005, peak: 0.0, light: 24, sat: 32, opacity: 1.0}
  ]

  defp ridges(rand, hue) do
    {paths, rand} =
      @layers
      |> Enum.with_index()
      |> Enum.map_reduce(rand, fn {layer, index}, rand -> ridge(rand, layer, hue + index * 6) end)

    {paths, rand}
  end

  defp ridge(rand, layer, hue) do
    {waves, rand} =
      Enum.map_reduce([{1.2, 0.55}, {2.7, 0.3}, {6.1, 0.15}], rand, fn {freq, weight}, rand ->
        {phase, rand} = between(rand, 0, 2 * :math.pi())
        {stretch, rand} = between(rand, 0.85, 1.25)
        {{freq * stretch, weight, phase}, rand}
      end)

    {peak_freq, rand} = between(rand, 3.5, 6.5)
    {peak_phase, rand} = between(rand, 0, 2 * :math.pi())

    {points, rand} =
      Enum.map_reduce(0..div(@width, @step), rand, fn i, rand ->
        x = i * @step
        t = x / @width

        rolling =
          Enum.reduce(waves, 0.0, fn {freq, weight, phase}, acc ->
            acc + weight * :math.sin(2 * :math.pi() * freq * t + phase)
          end)

        # Ridged: 1 - |sin| has a cusp at every crest, mapped onto [-1, 1].
        ridged = 1 - 2 * abs(:math.sin(:math.pi() * peak_freq * t + peak_phase))
        shape = (1 - layer.peak) * rolling + layer.peak * ridged

        {jitter, rand} = between(rand, -1.0, 1.0)

        # `shape` sits in roughly [-1, 1]; lift it so peaks rise from the base.
        y =
          @height *
            (layer.base - layer.height * (0.5 + 0.5 * shape) + layer.jag * jitter)

        {"#{x},#{fmt(y)}", rand}
      end)

    path =
      ~s|<path d="M0,#{@height} L#{Enum.join(points, " L")} L#{@width},#{@height} Z" | <>
        ~s|fill="#{hsl(hue, layer.sat, layer.light)}" opacity="#{layer.opacity}"/>|

    {path, rand}
  end

  defp between(rand, low, high) do
    {value, rand} = :rand.uniform_s(rand)
    {low + value * (high - low), rand}
  end

  defp hsl(hue, saturation, lightness) do
    "hsl(#{rem(round(hue), 360)}, #{saturation}%, #{lightness}%)"
  end

  defp fmt(number), do: :erlang.float_to_binary(number * 1.0, decimals: 1)
end
