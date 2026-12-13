import { bundleManager, common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { notifyLocalAppSettingsChanged } from '../core/SoftBusSettingsCodec';

const ICON_PREF_STORE: string = 'qyx-appearance';
const ICON_PREF_KEY: string = 'launcherIcon';

export class LauncherIconChoice {
  readonly id: string;
  readonly title: string;
  readonly image: Resource;

  constructor(id: string, title: string, image: Resource) {
    this.id = id;
    this.title = title;
    this.image = image;
  }
}

export class LauncherIconGroup {
  readonly id: string;
  readonly title: string;
  readonly icons: LauncherIconChoice[];

  constructor(id: string, title: string, icons: LauncherIconChoice[]) {
    this.id = id;
    this.title = title;
    this.icons = icons;
  }
}

export const DEFAULT_LAUNCHER_ICON: LauncherIconChoice =
  new LauncherIconChoice('', '珍珠蓝宝', $r('app.media.app_icon'));

const LIQUID_BIRD_ICONS: LauncherIconChoice[] = [
  DEFAULT_LAUNCHER_ICON,
  new LauncherIconChoice('qwitter_lg_01_01', '珍珠烟熏', $r('app.media.app_icon_lg_01_01')),
  new LauncherIconChoice('qwitter_lg_01_02', '推特冰蓝', $r('app.media.app_icon_lg_01_02')),
  new LauncherIconChoice('qwitter_lg_01_04', '香槟琥珀', $r('app.media.app_icon_lg_01_04')),
  new LauncherIconChoice('qwitter_lg_01_05', '日落三色', $r('app.media.app_icon_lg_01_05')),
  new LauncherIconChoice('qwitter_lg_01_06', '极光棱镜', $r('app.media.app_icon_lg_01_06'))
];

const GLASS_BUBBLE_ICONS: LauncherIconChoice[] = [
  new LauncherIconChoice('qwitter_lg_04_01', '珍珠经典', $r('app.media.app_icon_lg_04_01')),
  new LauncherIconChoice('qwitter_lg_04_02', '香槟流金', $r('app.media.app_icon_lg_04_02')),
  new LauncherIconChoice('qwitter_lg_04_03', '赛博紫蓝', $r('app.media.app_icon_lg_04_03')),
  new LauncherIconChoice('qwitter_lg_04_04', '薄荷祖母绿', $r('app.media.app_icon_lg_04_04')),
  new LauncherIconChoice('qwitter_lg_04_05', '落日绯橘', $r('app.media.app_icon_lg_04_05')),
  new LauncherIconChoice('qwitter_lg_04_06', '鸿蒙极光', $r('app.media.app_icon_lg_04_06'))
];

const CRYSTAL_WING_ICONS: LauncherIconChoice[] = [
  new LauncherIconChoice('qwitter_lg_02_01', '冰蓝钴翼', $r('app.media.app_icon_lg_02_01')),
  new LauncherIconChoice('qwitter_lg_02_02', '液态水银', $r('app.media.app_icon_lg_02_02')),
  new LauncherIconChoice('qwitter_lg_02_03', '翡翠冰青', $r('app.media.app_icon_lg_02_03')),
  new LauncherIconChoice('qwitter_lg_02_04', '樱粉紫罗兰', $r('app.media.app_icon_lg_02_04')),
  new LauncherIconChoice('qwitter_lg_02_05', '熔岩落日', $r('app.media.app_icon_lg_02_05')),
  new LauncherIconChoice('qwitter_lg_02_06', '星云棱镜', $r('app.media.app_icon_lg_02_06'))
];

const GLASS_QUILL_ICONS: LauncherIconChoice[] = [
  new LauncherIconChoice('qwitter_lg_03_01', '珍珠曜黑', $r('app.media.app_icon_lg_03_01')),
  new LauncherIconChoice('qwitter_lg_03_02', '钴蓝墨水', $r('app.media.app_icon_lg_03_02')),
  new LauncherIconChoice('qwitter_lg_03_03', '绯红鎏金', $r('app.media.app_icon_lg_03_03')),
  new LauncherIconChoice('qwitter_lg_03_04', '翠玉深青', $r('app.media.app_icon_lg_03_04')),
  new LauncherIconChoice('qwitter_lg_03_05', '玫瑰霞光', $r('app.media.app_icon_lg_03_05')),
  new LauncherIconChoice('qwitter_lg_03_06', '极光琉璃', $r('app.media.app_icon_lg_03_06'))
];

const INTERWOVEN_X_ICONS: LauncherIconChoice[] = [
  new LauncherIconChoice('qwitter_lg_05_01', '珍珠黑曜', $r('app.media.app_icon_lg_05_01')),
  new LauncherIconChoice('qwitter_lg_05_02', '冰川钴蓝', $r('app.media.app_icon_lg_05_02')),
  new LauncherIconChoice('qwitter_lg_05_03', '鎏金蓝宝', $r('app.media.app_icon_lg_05_03')),
  new LauncherIconChoice('qwitter_lg_05_04', '霓虹红青', $r('app.media.app_icon_lg_05_04')),
  new LauncherIconChoice('qwitter_lg_05_05', '琥珀紫霞', $r('app.media.app_icon_lg_05_05')),
  new LauncherIconChoice('qwitter_lg_05_06', '二向棱镜', $r('app.media.app_icon_lg_05_06'))
];

export const LAUNCHER_ICON_GROUPS: LauncherIconGroup[] = [
  new LauncherIconGroup('lg_01', '极简顺翼小鸟', LIQUID_BIRD_ICONS),
  new LauncherIconGroup('lg_04', '液态气泡镂空飞鸟', GLASS_BUBBLE_ICONS),
  new LauncherIconGroup('lg_02', '叠羽水晶小鸟', CRYSTAL_WING_ICONS),
  new LauncherIconGroup('lg_03', '液态玻璃羽毛笔', GLASS_QUILL_ICONS),
  new LauncherIconGroup('lg_05', '双材质交织羽翼 X', INTERWOVEN_X_ICONS)
];

export const LAUNCHER_ICONS: LauncherIconChoice[] = [
  ...LIQUID_BIRD_ICONS,
  ...GLASS_BUBBLE_ICONS,
  ...CRYSTAL_WING_ICONS,
  ...GLASS_QUILL_ICONS,
  ...INTERWOVEN_X_ICONS
];

export type LauncherIconWingKind = 'none' | 'bird_wing' | 'bubble_bird';

export const LAUNCHER_ICON_STORAGE_KEY: string = 'qyxLauncherIcon';

export function launcherIconWingKind(id: string): LauncherIconWingKind {
  const normalized = normalizeLauncherIcon(id);
  if (!normalized || normalized.startsWith('qwitter_lg_01_') || normalized.startsWith('qwitter_lg_02_')) {
    return 'bird_wing';
  }
  if (normalized.startsWith('qwitter_lg_04_')) {
    return 'bubble_bird';
  }
  return 'none';
}

export function isWingedBirdIcon(id: string): boolean {
  return launcherIconWingKind(id) !== 'none';
}

export function isValidLauncherIcon(id: string): boolean {
  return LAUNCHER_ICONS.some((icon: LauncherIconChoice) => icon.id === id);
}

export function normalizeLauncherIcon(id: string): string {
  return isValidLauncherIcon(id) ? id : '';
}

export function launcherIconImage(id: string): Resource {
  const found = LAUNCHER_ICONS.find((icon: LauncherIconChoice) => icon.id === id);
  return found ? found.image : DEFAULT_LAUNCHER_ICON.image;
}

export function initializeLauncherIcon(context: common.UIAbilityContext): void {
  let saved = '';
  try {
    const store = preferences.getPreferencesSync(context, { name: ICON_PREF_STORE });
    const raw = store.getSync(ICON_PREF_KEY, '');
    if (typeof raw === 'string') {
      saved = normalizeLauncherIcon(raw);
    }
  } catch (_) {}
  AppStorage.setOrCreate(LAUNCHER_ICON_STORAGE_KEY, saved);
}

export async function saveLauncherIconPreference(
  context: common.UIAbilityContext,
  id: string,
  emitSync: boolean = true
): Promise<void> {
  const normalized = normalizeLauncherIcon(id);
  const prev = AppStorage.get<string>(LAUNCHER_ICON_STORAGE_KEY);
  AppStorage.setOrCreate(LAUNCHER_ICON_STORAGE_KEY, normalized);
  try {
    const store = await preferences.getPreferences(context, { name: ICON_PREF_STORE });
    await store.put(ICON_PREF_KEY, normalized);
    await store.flush();
  } catch (_) {}
  if (emitSync && prev !== normalized) {
    notifyLocalAppSettingsChanged('launcherIcon');
  }
}

export async function readLauncherIcon(): Promise<string> {
  const icons = await bundleManager.getAlternateIcons();
  const enabled = icons.find((icon: bundleManager.AlternateIconInfo) => icon.enabled)?.iconName || '';
  return normalizeLauncherIcon(enabled);
}
