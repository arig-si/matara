<script lang="ts">
  import type { Snippet } from 'svelte'

  interface Props {
    title: string
    description?: string
    above?: Snippet
    actions?: Snippet
    children?: Snippet
  }

  let { title, description, above, actions, children }: Props = $props()
</script>

<header class="flex flex-col gap-2">
  {@render above?.()}
  <div class="flex flex-wrap items-start justify-between gap-4">
    <div class="min-w-0 flex-1 basis-60">
      <h1 class="font-display text-3xl leading-tight font-extrabold wrap-anywhere sm:text-4xl">{title}</h1>
      {#if description}<p class="mt-1 text-muted-foreground">{description}</p>{/if}
    </div>
    {#if actions}<div class="flex flex-wrap items-center gap-2">{@render actions()}</div>{/if}
  </div>
  {@render children?.()}
</header>
