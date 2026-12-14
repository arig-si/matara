<script lang="ts">
  import Surface from '../../atoms/surface/Surface.svelte'
  import Logo from '../../molecules/logo/Logo.svelte'

  interface Props {
    tagline: string
  }

  let { tagline }: Props = $props()
</script>

<Surface surface="brand" class="flex h-full flex-col items-center justify-center gap-3 px-6 py-5 text-center lg:min-h-96 lg:gap-10 lg:px-10 lg:py-8">
  <Logo layout="stacked" tone="inverted" class="text-[1.75rem] sm:text-[2.5rem] lg:text-[3.5rem]" />
  <p class="max-w-xs font-display text-base leading-snug sm:text-xl font-bold text-balance lg:text-3xl">{tagline}</p>
</Surface>
