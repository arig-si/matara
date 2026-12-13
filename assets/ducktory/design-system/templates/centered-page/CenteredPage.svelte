<script lang="ts">
  import type { Snippet } from 'svelte'
  import Card from '../../molecules/card/Card.svelte'

  interface Props {
    title: string
    description?: string
    children?: Snippet
  }

  let { title, description, children }: Props = $props()
</script>

<div class="mx-auto w-full max-w-md px-4 py-10 sm:py-16">
  <Card class="gap-6 p-6 sm:p-8">
    <header class="flex flex-col gap-2 text-center">
      <h1 class="font-display text-3xl leading-tight font-extrabold wrap-anywhere">{title}</h1>
      {#if description}<p class="text-muted-foreground">{description}</p>{/if}
    </header>
    {@render children?.()}
  </Card>
</div>
