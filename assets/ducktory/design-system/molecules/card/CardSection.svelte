<script lang="ts">
  import type { Snippet } from 'svelte'
  import Separator from '../../atoms/separator/Separator.svelte'

  let { title, children }: { title: string; children?: Snippet } = $props()

  const titleId = $props.id()
</script>

<section data-slot="card-section" aria-labelledby={titleId} class="flex flex-col gap-medium">
  <Separator />
  <h4 id={titleId} class="font-display text-base leading-tight font-bold">{title}</h4>
  {@render children?.()}
</section>
