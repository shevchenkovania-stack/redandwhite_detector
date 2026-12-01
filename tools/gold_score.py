#!/usr/bin/env python3
"""Первая настоящая метрика счёта: разметка из шагов калибровки.

Идея простая и дешёвая. Шаги калибровки пишутся в CSV и являются готовыми
метками того, что горело на самом деле:

  bg        — обе лампы выключены (фон);
  white_on  — белая горит наверняка;
  red_on    — красная горит наверняка;
  both_on   — горят обе.

По этим окнам видно главное: мерит ли вообще детектор лампу и считает ли её.
Ручная расшифровка видео для этого не нужна, и это первый корпус, на котором
можно честить любой новый способ счёта.

Запуск:  python tools/gold_score.py <папка с пакетами|features.csv> [-v]
"""
import csv
import glob
import os
import sys

# Что горит в каждом шаге калибровки: (белая, красная).
LIT = {'bg': (0, 0), 'white_on': (1, 0), 'red_on': (0, 1), 'both_on': (1, 1)}
# Максимум четырёх рядов — тот самый общий признак, по которому v5 ищет вспышку.
ROWS = ('white_cool_frac', 'white_warm_frac', 'red_cool_frac', 'red_warm_frac')
SHORT = dict(zip(ROWS, ('холБ', 'тёпБ', 'холК', 'тёпК')))
# Признак «прицела»: центр зоны против её же остальной части. Он уже мерится
# (v6Spatial выключен только из РЕШЕНИЯ) и лежит в CSV, поэтому его видно здесь
# бесплатно: если он различает лампы лучше общего максимума, направление ясно.
SIGHT = ('white_center_contrast', 'red_center_contrast')


def num(row, key):
    """Число из строки CSV; пустое и мусорное — ноль, а не исключение."""
    try:
        return float(row.get(key) or 0.0)
    except ValueError:
        return 0.0


def peak(row):
    return max(num(row, c) for c in ROWS)


def load(path):
    with open(path, encoding='utf-8', newline='') as f:
        return list(csv.DictReader(f))


def intervals(rows):
    """Сжать последовательные кадры одного шага калибровки в окна."""
    out, start, step = [], 0, rows[0].get('calibration_step') or ''
    for i in range(1, len(rows) + 1):
        cur = (rows[i].get('calibration_step') or '') if i < len(rows) else None
        if cur != step:
            if step in LIT and i - 1 > start:
                out.append((step, start, i - 1))
            start, step = i, cur
    return out


def spans(rows, key):
    """Моменты, когда флаг становится 1 после 0 — то есть засчитанное событие."""
    hits, prev = [], '0'
    for i, r in enumerate(rows):
        v = (r.get(key) or '0').strip()
        if v == '1' and prev != '1':
            hits.append(i)
        prev = v
    return hits


def score(path, verbose):
    rows = load(path)
    if not rows:
        return None
    tag = os.path.basename(os.path.dirname(path))[-14:] or 'csv'
    fps = (len(rows) - 1) * 1000.0 / max(1, num(rows[-1], 'timestamp_ms') - num(rows[0], 'timestamp_ms'))
    print(f'\n=== {tag}  {len(rows)} кадров, {fps:.1f} к/с ===')
    print(f'{"окно":9} {"сек":>5} | {"coolW":>6} {"warmW":>6} {"coolR":>6} {"warmR":>6} '
          f'{"пол":>6} {"подъём":>7} | {"главный":6} {"прицБ":>6} {"прицК":>6} '
          f'{"Б":>3} {"К":>3} {"вердикт"}')
    misses = 0
    for step, a, b in intervals(rows):
        seg = rows[a:b + 1]
        # Пол берём из 20 кадров ДО окна: именно их видит детектор в момент,
        # когда вспышка только началась. Внутри окна пол уже съеден горением.
        pre = [peak(r) for r in rows[max(0, a - 20):a]] or [peak(rows[0])]
        pre.sort()
        floor = pre[max(0, int(0.2 * len(pre)) - 1)]
        top = max(peak(r) for r in seg)
        rise = top - floor
        want_w, want_r = LIT[step]
        got_w = len(spans(seg, 'lit_white'))
        got_r = len(spans(seg, 'lit_red'))
        ok = (got_w > 0) == bool(want_w) and (got_r > 0) == bool(want_r)
        misses += 0 if ok else 1
        # Кто держит общий максимум на самом ярком кадре окна: если не тот
        # канал, что реально горит, вспышка структурно невидима.
        bright = max(seg, key=peak)
        boss = SHORT[max(ROWS, key=lambda c: num(bright, c))]
        print(f'{step:9} {(b - a + 1) / max(fps, .1):5.1f} | '
              + ' '.join(f'{max(num(r, c) for r in seg):6.3f}' for c in ROWS)
              + f' {floor:6.3f} {rise:7.3f} | {boss:6} '
              + ' '.join(f'{max(num(r, c) for r in seg):6.3f}' for c in SIGHT)
              + f' {got_w:3d} {got_r:3d} ' + ('есть' if ok else 'ПУСТО'))
        if verbose:
            for r in seg[::max(1, len(seg) // 8)]:
                print('   ', ' '.join(f'{c}={num(r, c):.3f}' for c in ROWS),
                      f'rise={num(r, "white_rise"):.3f} lvl={num(r, "white_level"):.3f}',
                      f'st={r.get("state")}')
    run = [r for r in rows if not (r.get('calibration_step') or '')]
    if run:
        print(f'боевая часть: {len(run)} кадров, событий Б={len(spans(run, "lit_white"))} '
              f'К={len(spans(run, "lit_red"))}')
    return misses


def main():
    # Кириллица в отчёте: консоль Windows по умолчанию её не печатает.
    sys.stdout.reconfigure(encoding='utf-8')
    args = [a for a in sys.argv[1:] if a != '-v']
    verbose = '-v' in sys.argv
    if not args:
        print(__doc__)
        return 2
    target = args[0]
    files = ([target] if target.endswith('.csv')
             else sorted(glob.glob(os.path.join(target, '**', 'features.csv'), recursive=True)))
    total = 0
    for f in files:
        m = score(f, verbose)
        total += m or 0
    print(f'\nокон калибровки с неверным счётом: {total} из всех пакетов ({len(files)})')
    return 0


if __name__ == '__main__':
    sys.exit(main())
