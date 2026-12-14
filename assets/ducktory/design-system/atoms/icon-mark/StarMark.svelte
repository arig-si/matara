<script lang="ts">
  import { StarIcon } from '@lucide/svelte'
  import IconMark from './IconMark.svelte'

  let { label }: { label: string } = $props()
</script>

<IconMark icon={StarIcon} {label} filled />
