<script lang="ts">
  import { LockIcon, LockOpenIcon } from '@lucide/svelte'
  import { IconMark } from '../../design-system'

  let { frozen }: { frozen: boolean } = $props()
</script>

<IconMark icon={frozen ? LockIcon : LockOpenIcon} label={frozen ? 'Frozen' : 'Editable'} />
