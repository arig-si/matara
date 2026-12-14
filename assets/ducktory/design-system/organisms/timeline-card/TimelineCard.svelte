<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import Card from '../../molecules/card/Card.svelte'
  import Gantt from '../gantt/Gantt.svelte'

  let { title, ...timeline }: { title: string } & ComponentProps<typeof Gantt> = $props()
</script>

<Card class="min-w-0 gap-medium p-3 sm:p-6" {title}>
  <Gantt {...timeline} />
</Card>
