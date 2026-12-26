# frozen_string_literal: true

# This file is a Ruby port of fast-diff 1.3.0
# (https://github.com/jhchen/fast-diff), which is a cut-down copy of Neil
# Fraser's diff-match-patch. Both are under the Apache License 2.0:
#
#   Copyright 2006 Google Inc.
#   Licensed under the Apache License, Version 2.0 (the "License");
#   you may not use this file except in compliance with the License.
#   You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
#   Unless required by applicable law or agreed to in writing, software
#   distributed under the License is distributed on an "AS IS" BASIS,
#   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
#   See the License for the specific language governing permissions and
#   limitations under the License.
#
# Strings here are "in units" (see JS::UNITS): one character per UTF-16 code
# unit, as in JavaScript, so every index and length is the same as fast-diff's.

module QuillDelta
  # Text diff with the same results as the npm package fast-diff 1.3.0.
  module FastDiff
    DELETE = -1
    INSERT = 1
    EQUAL = 0

    EMPTY = "".encode(JS::UNITS).freeze

    # fast-diff's diff(text1, text2, cursor_pos, cleanup).
    #
    # Returns [operation, text] pairs where operation is DELETE (-1), INSERT
    # (1) or EQUAL (0). cursor_pos is an index into text1 in UTF-16 code units,
    # or a Hash { "oldRange" => { "index", "length" }, "newRange" => {...} }
    # (Symbol or snake_case keys work too) describing the selection before and
    # after the edit; it helps pick the most likely edit.
    def self.diff(text1, text2, cursor_pos = nil, cleanup = false)
      result = diff_units(JS.to_units(text1), JS.to_units(text2), cursor_pos, cleanup)
      result.map { |op, text| [op, JS.from_units(text)] }
    end

    # diff on Strings that are already in units.
    def self.diff_units(text1, text2, cursor_pos = nil, cleanup = false)
      Engine.diff_main(text1, text2, cursor_pos, cleanup, true)
    end

    # The algorithm itself, kept close to fast-diff's code.
    module Engine
      module_function

      def unit_at(str, i)
        return nil if i.negative? || i >= str.length

        str.byteslice(i * 4, 4).unpack1("V")
      end

      # JavaScript's substring: negative indexes count as 0, swapped when reversed.
      def sub(str, start, finish = nil)
        n = str.length
        start = start.clamp(0, n)
        finish = finish.nil? ? n : finish.clamp(0, n)
        start, finish = finish, start if start > finish
        str[start, finish - start]
      end

      # JavaScript's slice (negative indexes count from the end).
      def js_slice(str, start, finish = nil)
        n = str.length
        start = start.negative? ? [n + start, 0].max : [start, n].min
        finish = finish.nil? ? n : (finish.negative? ? [n + finish, 0].max : [finish, n].min)
        return EMPTY if start >= finish

        str[start, finish - start]
      end

      def head(str, n)
        n <= 0 ? EMPTY : str[0, n]
      end

      def tail_from(str, i)
        i >= str.length ? EMPTY : str[i..]
      end

      def find(str, pattern, from = 0)
        return -1 if from > str.length

        str.index(pattern, from) || -1
      end

      def pair_start?(str, i)
        u = unit_at(str, i)
        !u.nil? && u.between?(JS::HIGH_FIRST, JS::HIGH_LAST)
      end

      def pair_end?(str, i)
        u = unit_at(str, i)
        !u.nil? && u.between?(JS::LOW_FIRST, JS::LOW_LAST)
      end

      def starts_with_pair_end?(str)
        pair_end?(str, 0)
      end

      def ends_with_pair_start?(str)
        pair_start?(str, str.length - 1)
      end

      def diff_main(text1, text2, cursor_pos = nil, cleanup = false, fix_unicode = false)
        if text1 == text2
          return text1.empty? ? [] : [[EQUAL, text1]]
        end

        unless cursor_pos.nil?
          editdiff = find_cursor_edit_diff(text1, text2, cursor_pos)
          return editdiff if editdiff
        end

        commonlength = common_prefix(text1, text2)
        commonprefix = head(text1, commonlength)
        text1 = tail_from(text1, commonlength)
        text2 = tail_from(text2, commonlength)

        commonlength = common_suffix(text1, text2)
        commonsuffix = tail_from(text1, text1.length - commonlength)
        text1 = head(text1, text1.length - commonlength)
        text2 = head(text2, text2.length - commonlength)

        diffs = compute(text1, text2)

        diffs.unshift([EQUAL, commonprefix]) unless commonprefix.empty?
        diffs.push([EQUAL, commonsuffix]) unless commonsuffix.empty?
        cleanup_merge(diffs, fix_unicode)
        cleanup_semantic(diffs) if cleanup
        diffs
      end

      def compute(text1, text2)
        return [[INSERT, text2]] if text1.empty?
        return [[DELETE, text1]] if text2.empty?

        longtext, shorttext = text1.length > text2.length ? [text1, text2] : [text2, text1]
        i = find(longtext, shorttext)
        if i != -1
          diffs = [
            [INSERT, head(longtext, i)],
            [EQUAL, shorttext],
            [INSERT, tail_from(longtext, i + shorttext.length)]
          ]
          diffs[0][0] = diffs[2][0] = DELETE if text1.length > text2.length
          return diffs
        end

        return [[DELETE, text1], [INSERT, text2]] if shorttext.length == 1

        hm = half_match(text1, text2)
        if hm
          text1_a, text1_b, text2_a, text2_b, mid_common = hm
          diffs_a = diff_main(text1_a, text2_a)
          diffs_b = diff_main(text1_b, text2_b)
          return diffs_a + [[EQUAL, mid_common]] + diffs_b
        end

        bisect(text1, text2)
      end

      def bisect(text1, text2)
        a = text1.unpack("V*")
        b = text2.unpack("V*")
        text1_length = a.size
        text2_length = b.size
        max_d = (text1_length + text2_length + 1) / 2
        v_offset = max_d
        v_length = 2 * max_d
        v1 = Array.new(v_length, -1)
        v2 = Array.new(v_length, -1)
        v1[v_offset + 1] = 0
        v2[v_offset + 1] = 0
        delta = text1_length - text2_length
        front = delta.odd?
        k1start = k1end = k2start = k2end = 0
        max_d.times do |d|
          k1 = -d + k1start
          while k1 <= d - k1end
            k1_offset = v_offset + k1
            x1 =
              if k1 == -d || (k1 != d && v1[k1_offset - 1] < v1[k1_offset + 1])
                v1[k1_offset + 1]
              else
                v1[k1_offset - 1] + 1
              end
            y1 = x1 - k1
            while x1 < text1_length && y1 < text2_length && a[x1] == b[y1]
              x1 += 1
              y1 += 1
            end
            v1[k1_offset] = x1
            if x1 > text1_length
              k1end += 2
            elsif y1 > text2_length
              k1start += 2
            elsif front
              k2_offset = v_offset + delta - k1
              if k2_offset >= 0 && k2_offset < v_length && v2[k2_offset] != -1
                x2 = text1_length - v2[k2_offset]
                return bisect_split(text1, text2, x1, y1) if x1 >= x2
              end
            end
            k1 += 2
          end

          k2 = -d + k2start
          while k2 <= d - k2end
            k2_offset = v_offset + k2
            x2 =
              if k2 == -d || (k2 != d && v2[k2_offset - 1] < v2[k2_offset + 1])
                v2[k2_offset + 1]
              else
                v2[k2_offset - 1] + 1
              end
            y2 = x2 - k2
            while x2 < text1_length && y2 < text2_length &&
                  a[text1_length - x2 - 1] == b[text2_length - y2 - 1]
              x2 += 1
              y2 += 1
            end
            v2[k2_offset] = x2
            if x2 > text1_length
              k2end += 2
            elsif y2 > text2_length
              k2start += 2
            elsif !front
              k1_offset = v_offset + delta - k2
              if k1_offset >= 0 && k1_offset < v_length && v1[k1_offset] != -1
                x1 = v1[k1_offset]
                y1 = v_offset + x1 - k1_offset
                x2 = text1_length - x2
                return bisect_split(text1, text2, x1, y1) if x1 >= x2
              end
            end
            k2 += 2
          end
        end
        [[DELETE, text1], [INSERT, text2]]
      end

      def bisect_split(text1, text2, x, y)
        diff_main(head(text1, x), head(text2, y)) + diff_main(tail_from(text1, x), tail_from(text2, y))
      end

      def common_prefix(text1, text2)
        return 0 if text1.empty? || text2.empty? || unit_at(text1, 0) != unit_at(text2, 0)

        pointermin = 0
        pointermax = [text1.length, text2.length].min
        pointermid = pointermax
        pointerstart = 0
        while pointermin < pointermid
          if text1[pointerstart, pointermid - pointerstart] == text2[pointerstart, pointermid - pointerstart]
            pointermin = pointermid
            pointerstart = pointermin
          else
            pointermax = pointermid
          end
          pointermid = ((pointermax - pointermin) / 2) + pointermin
        end
        pointermid -= 1 if pair_start?(text1, pointermid - 1)
        pointermid
      end

      def common_overlap(text1, text2)
        text1_length = text1.length
        text2_length = text2.length
        return 0 if text1_length.zero? || text2_length.zero?

        if text1_length > text2_length
          text1 = tail_from(text1, text1_length - text2_length)
        elsif text1_length < text2_length
          text2 = head(text2, text1_length)
        end
        text_length = [text1_length, text2_length].min
        return text_length if text1 == text2

        best = 0
        length = 1
        loop do
          pattern = sub(text1, text_length - length)
          found = find(text2, pattern)
          return best if found == -1

          length += found
          if found.zero? || sub(text1, text_length - length) == sub(text2, 0, length)
            best = length
            length += 1
          end
        end
      end

      def common_suffix(text1, text2)
        if text1.empty? || text2.empty? || unit_at(text1, text1.length - 1) != unit_at(text2, text2.length - 1)
          return 0
        end

        pointermin = 0
        pointermax = [text1.length, text2.length].min
        pointermid = pointermax
        pointerend = 0
        while pointermin < pointermid
          if text1[text1.length - pointermid, pointermid - pointerend] ==
             text2[text2.length - pointermid, pointermid - pointerend]
            pointermin = pointermid
            pointerend = pointermin
          else
            pointermax = pointermid
          end
          pointermid = ((pointermax - pointermin) / 2) + pointermin
        end
        pointermid -= 1 if pair_end?(text1, text1.length - pointermid)
        pointermid
      end

      def half_match_i(longtext, shorttext, i)
        seed = longtext[i, longtext.length / 4] || EMPTY
        j = -1
        best_common = EMPTY
        best_longtext_a = best_longtext_b = best_shorttext_a = best_shorttext_b = EMPTY
        loop do
          j = find(shorttext, seed, j + 1)
          break if j == -1

          prefix_length = common_prefix(tail_from(longtext, i), tail_from(shorttext, j))
          suffix_length = common_suffix(head(longtext, i), head(shorttext, j))
          next unless best_common.length < suffix_length + prefix_length

          best_common = sub(shorttext, j - suffix_length, j) + shorttext[j, prefix_length]
          best_longtext_a = sub(longtext, 0, i - suffix_length)
          best_longtext_b = tail_from(longtext, i + prefix_length)
          best_shorttext_a = sub(shorttext, 0, j - suffix_length)
          best_shorttext_b = tail_from(shorttext, j + prefix_length)
        end
        return nil unless best_common.length * 2 >= longtext.length

        [best_longtext_a, best_longtext_b, best_shorttext_a, best_shorttext_b, best_common]
      end

      def half_match(text1, text2)
        longtext, shorttext = text1.length > text2.length ? [text1, text2] : [text2, text1]
        return nil if longtext.length < 4 || shorttext.length * 2 < longtext.length

        hm1 = half_match_i(longtext, shorttext, (longtext.length + 3) / 4)
        hm2 = half_match_i(longtext, shorttext, (longtext.length + 1) / 2)
        return nil if hm1.nil? && hm2.nil?

        hm =
          if hm2.nil? then hm1
          elsif hm1.nil? then hm2
          else
            hm1[4].length > hm2[4].length ? hm1 : hm2
          end

        if text1.length > text2.length
          text1_a, text1_b, text2_a, text2_b = hm
        else
          text2_a, text2_b, text1_a, text1_b = hm
        end
        [text1_a, text1_b, text2_a, text2_b, hm[4]]
      end

      def cleanup_semantic(diffs)
        changes = false
        # A stack of equality indexes kept the way fast-diff keeps it: its
        # length counter can go below zero, and the next pushes then land at
        # negative indexes. A Hash copies that exactly.
        equalities = {}
        equalities_length = 0
        lastequality = nil
        pointer = 0
        length_insertions1 = length_deletions1 = 0
        length_insertions2 = length_deletions2 = 0
        while pointer < diffs.size
          if diffs[pointer][0] == EQUAL
            equalities[equalities_length] = pointer
            equalities_length += 1
            length_insertions1 = length_insertions2
            length_deletions1 = length_deletions2
            length_insertions2 = 0
            length_deletions2 = 0
            lastequality = diffs[pointer][1]
          else
            if diffs[pointer][0] == INSERT
              length_insertions2 += diffs[pointer][1].length
            else
              length_deletions2 += diffs[pointer][1].length
            end
            if lastequality && !lastequality.empty? &&
               lastequality.length <= [length_insertions1, length_deletions1].max &&
               lastequality.length <= [length_insertions2, length_deletions2].max
              top = equalities[equalities_length - 1]
              diffs.insert(top, [DELETE, lastequality])
              diffs[top + 1][0] = INSERT
              equalities_length -= 2
              pointer = equalities_length.positive? ? equalities[equalities_length - 1] : -1
              length_insertions1 = length_deletions1 = 0
              length_insertions2 = length_deletions2 = 0
              lastequality = nil
              changes = true
            end
          end
          pointer += 1
        end

        cleanup_merge(diffs) if changes
        cleanup_semantic_lossless(diffs)

        pointer = 1
        while pointer < diffs.size
          if diffs[pointer - 1][0] == DELETE && diffs[pointer][0] == INSERT
            deletion = diffs[pointer - 1][1]
            insertion = diffs[pointer][1]
            overlap_length1 = common_overlap(deletion, insertion)
            overlap_length2 = common_overlap(insertion, deletion)
            if overlap_length1 >= overlap_length2
              if overlap_length1 >= deletion.length / 2.0 || overlap_length1 >= insertion.length / 2.0
                diffs.insert(pointer, [EQUAL, head(insertion, overlap_length1)])
                diffs[pointer - 1][1] = head(deletion, deletion.length - overlap_length1)
                diffs[pointer + 1][1] = tail_from(insertion, overlap_length1)
                pointer += 1
              end
            elsif overlap_length2 >= deletion.length / 2.0 || overlap_length2 >= insertion.length / 2.0
              diffs.insert(pointer, [EQUAL, head(deletion, overlap_length2)])
              diffs[pointer - 1][0] = INSERT
              diffs[pointer - 1][1] = head(insertion, insertion.length - overlap_length2)
              diffs[pointer + 1][0] = DELETE
              diffs[pointer + 1][1] = tail_from(deletion, overlap_length2)
              pointer += 1
            end
            pointer += 1
          end
          pointer += 1
        end
      end

      # JavaScript's \s, which differs from Ruby's.
      WHITESPACE = [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004,
                    0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
                    0xFEFF].freeze
      LF = 0x0A
      CR = 0x0D

      def alnum?(u)
        u.between?(0x30, 0x39) || u.between?(0x41, 0x5A) || u.between?(0x61, 0x7A)
      end

      # /\n\r?\n$/
      def blankline_end?(str)
        n = str.length
        return false if n < 2 || unit_at(str, n - 1) != LF

        unit_at(str, n - 2) == LF || (n >= 3 && unit_at(str, n - 2) == CR && unit_at(str, n - 3) == LF)
      end

      # /^\r?\n\r?\n/
      def blankline_start?(str)
        i = 0
        i += 1 if unit_at(str, i) == CR
        return false unless unit_at(str, i) == LF

        i += 1
        i += 1 if unit_at(str, i) == CR
        unit_at(str, i) == LF
      end

      def semantic_score(one, two)
        return 6 if one.empty? || two.empty?

        char1 = unit_at(one, one.length - 1)
        char2 = unit_at(two, 0)
        non_alnum1 = !alnum?(char1)
        non_alnum2 = !alnum?(char2)
        whitespace1 = non_alnum1 && WHITESPACE.include?(char1)
        whitespace2 = non_alnum2 && WHITESPACE.include?(char2)
        line_break1 = whitespace1 && (char1 == CR || char1 == LF)
        line_break2 = whitespace2 && (char2 == CR || char2 == LF)
        blank_line1 = line_break1 && blankline_end?(one)
        blank_line2 = line_break2 && blankline_start?(two)
        return 5 if blank_line1 || blank_line2
        return 4 if line_break1 || line_break2
        return 3 if non_alnum1 && !whitespace1 && whitespace2
        return 2 if whitespace1 || whitespace2
        return 1 if non_alnum1 || non_alnum2

        0
      end

      def cleanup_semantic_lossless(diffs)
        pointer = 1
        while pointer < diffs.size - 1
          if diffs[pointer - 1][0] == EQUAL && diffs[pointer + 1][0] == EQUAL
            equality1 = diffs[pointer - 1][1]
            edit = diffs[pointer][1]
            equality2 = diffs[pointer + 1][1]

            common_offset = common_suffix(equality1, edit)
            if common_offset.positive?
              common_string = tail_from(edit, edit.length - common_offset)
              equality1 = head(equality1, equality1.length - common_offset)
              edit = common_string + head(edit, edit.length - common_offset)
              equality2 = common_string + equality2
            end

            best_equality1 = equality1
            best_edit = edit
            best_equality2 = equality2
            best_score = semantic_score(equality1, edit) + semantic_score(edit, equality2)
            while head(edit, 1) == head(equality2, 1)
              equality1 += head(edit, 1)
              edit = tail_from(edit, 1) + head(equality2, 1)
              equality2 = tail_from(equality2, 1)
              score = semantic_score(equality1, edit) + semantic_score(edit, equality2)
              next unless score >= best_score

              best_score = score
              best_equality1 = equality1
              best_edit = edit
              best_equality2 = equality2
            end

            if diffs[pointer - 1][1] != best_equality1
              if best_equality1.empty?
                diffs.delete_at(pointer - 1)
                pointer -= 1
              else
                diffs[pointer - 1][1] = best_equality1
              end
              diffs[pointer][1] = best_edit
              if best_equality2.empty?
                diffs.delete_at(pointer + 1)
                pointer -= 1
              else
                diffs[pointer + 1][1] = best_equality2
              end
            end
          end
          pointer += 1
        end
      end

      def cleanup_merge(diffs, fix_unicode = false)
        diffs.push([EQUAL, EMPTY])
        pointer = 0
        count_delete = 0
        count_insert = 0
        text_delete = EMPTY
        text_insert = EMPTY
        while pointer < diffs.size
          if pointer < diffs.size - 1 && diffs[pointer][1].empty?
            diffs.delete_at(pointer)
            next
          end
          case diffs[pointer][0]
          when INSERT
            count_insert += 1
            text_insert += diffs[pointer][1]
            pointer += 1
          when DELETE
            count_delete += 1
            text_delete += diffs[pointer][1]
            pointer += 1
          when EQUAL
            previous_equality = pointer - count_insert - count_delete - 1
            if fix_unicode
              if previous_equality >= 0 && ends_with_pair_start?(diffs[previous_equality][1])
                prev_text = diffs[previous_equality][1]
                stray = tail_from(prev_text, prev_text.length - 1)
                diffs[previous_equality][1] = head(prev_text, prev_text.length - 1)
                text_delete = stray + text_delete
                text_insert = stray + text_insert
                if diffs[previous_equality][1].empty?
                  diffs.delete_at(previous_equality)
                  pointer -= 1
                  k = previous_equality - 1
                  if k >= 0 && diffs[k][0] == INSERT
                    count_insert += 1
                    text_insert = diffs[k][1] + text_insert
                    k -= 1
                  end
                  if k >= 0 && diffs[k][0] == DELETE
                    count_delete += 1
                    text_delete = diffs[k][1] + text_delete
                    k -= 1
                  end
                  previous_equality = k
                end
              end
              if starts_with_pair_end?(diffs[pointer][1])
                stray = head(diffs[pointer][1], 1)
                diffs[pointer][1] = tail_from(diffs[pointer][1], 1)
                text_delete += stray
                text_insert += stray
              end
            end
            if pointer < diffs.size - 1 && diffs[pointer][1].empty?
              diffs.delete_at(pointer)
              next
            end
            if !text_delete.empty? || !text_insert.empty?
              if !text_delete.empty? && !text_insert.empty?
                commonlength = common_prefix(text_insert, text_delete)
                if commonlength != 0
                  if previous_equality >= 0
                    diffs[previous_equality][1] += head(text_insert, commonlength)
                  else
                    diffs.unshift([EQUAL, head(text_insert, commonlength)])
                    pointer += 1
                  end
                  text_insert = tail_from(text_insert, commonlength)
                  text_delete = tail_from(text_delete, commonlength)
                end
                commonlength = common_suffix(text_insert, text_delete)
                if commonlength != 0
                  diffs[pointer][1] = tail_from(text_insert, text_insert.length - commonlength) + diffs[pointer][1]
                  text_insert = head(text_insert, text_insert.length - commonlength)
                  text_delete = head(text_delete, text_delete.length - commonlength)
                end
              end
              n = count_insert + count_delete
              if text_delete.empty? && text_insert.empty?
                diffs.slice!(pointer - n, n)
                pointer -= n
              elsif text_delete.empty?
                diffs[pointer - n, n] = [[INSERT, text_insert]]
                pointer = pointer - n + 1
              elsif text_insert.empty?
                diffs[pointer - n, n] = [[DELETE, text_delete]]
                pointer = pointer - n + 1
              else
                diffs[pointer - n, n] = [[DELETE, text_delete], [INSERT, text_insert]]
                pointer = pointer - n + 2
              end
            end
            if pointer != 0 && diffs[pointer - 1][0] == EQUAL
              diffs[pointer - 1][1] += diffs[pointer][1]
              diffs.delete_at(pointer)
            else
              pointer += 1
            end
            count_insert = 0
            count_delete = 0
            text_delete = EMPTY
            text_insert = EMPTY
          end
        end
        diffs.pop if diffs[-1][1].empty?

        changes = false
        pointer = 1
        while pointer < diffs.size - 1
          if diffs[pointer - 1][0] == EQUAL && diffs[pointer + 1][0] == EQUAL
            prev = diffs[pointer - 1][1]
            cur = diffs[pointer][1]
            nxt = diffs[pointer + 1][1]
            if sub(cur, cur.length - prev.length) == prev
              diffs[pointer][1] = prev + sub(cur, 0, cur.length - prev.length)
              diffs[pointer + 1][1] = prev + nxt
              diffs.delete_at(pointer - 1)
              changes = true
            elsif head(cur, nxt.length) == nxt
              diffs[pointer - 1][1] += nxt
              diffs[pointer][1] = tail_from(cur, nxt.length) + nxt
              diffs.delete_at(pointer + 1)
              changes = true
            end
          end
          pointer += 1
        end
        cleanup_merge(diffs, fix_unicode) if changes
      end

      def make_edit_splice(before, old_middle, new_middle, after)
        return nil if ends_with_pair_start?(before) || starts_with_pair_end?(after)

        [[EQUAL, before], [DELETE, old_middle], [INSERT, new_middle], [EQUAL, after]].reject { |t| t[1].empty? }
      end

      def range_of(value, name, snake)
        return nil unless value.is_a?(Hash)

        [name, name.to_sym, snake, snake.to_sym].each do |key|
          return value[key] if value.key?(key)
        end
        nil
      end

      def field(range, name)
        return range[name] if range.key?(name)

        range.fetch(name.to_sym)
      end

      def find_cursor_edit_diff(old_text, new_text, cursor_pos)
        if JS.number?(cursor_pos)
          old_range = { "index" => cursor_pos.to_i, "length" => 0 }
          new_range = nil
        else
          old_range = range_of(cursor_pos, "oldRange", "old_range")
          new_range = range_of(cursor_pos, "newRange", "new_range")
        end
        old_length = old_text.length
        new_length = new_text.length
        old_range_length = field(old_range, "length")
        if old_range_length.zero? && (new_range.nil? || field(new_range, "length").zero?)
          old_cursor = field(old_range, "index").to_i
          old_before = js_slice(old_text, 0, old_cursor)
          old_after = js_slice(old_text, old_cursor)
          maybe_new_cursor = new_range.nil? ? nil : field(new_range, "index").to_i

          # Is this an insert or delete right before old_cursor?
          new_cursor = old_cursor + new_length - old_length
          if (maybe_new_cursor.nil? || maybe_new_cursor == new_cursor) && new_cursor >= 0 && new_cursor <= new_length
            new_before = head(new_text, new_cursor)
            new_after = tail_from(new_text, new_cursor)
            if new_after == old_after
              prefix_length = [old_cursor, new_cursor].min
              old_prefix = js_slice(old_before, 0, prefix_length)
              new_prefix = js_slice(new_before, 0, prefix_length)
              if old_prefix == new_prefix
                old_middle = js_slice(old_before, prefix_length)
                new_middle = js_slice(new_before, prefix_length)
                return make_edit_splice(old_prefix, old_middle, new_middle, old_after)
              end
            end
          end

          # Is this an insert or delete right after old_cursor?
          if maybe_new_cursor.nil? || maybe_new_cursor == old_cursor
            cursor = old_cursor
            new_before = js_slice(new_text, 0, cursor)
            new_after = js_slice(new_text, cursor)
            if new_before == old_before
              suffix_length = [old_length - cursor, new_length - cursor].min
              old_suffix = js_slice(old_after, old_after.length - suffix_length)
              new_suffix = js_slice(new_after, new_after.length - suffix_length)
              if old_suffix == new_suffix
                old_middle = js_slice(old_after, 0, old_after.length - suffix_length)
                new_middle = js_slice(new_after, 0, new_after.length - suffix_length)
                return make_edit_splice(old_before, old_middle, new_middle, old_suffix)
              end
            end
          end
        end

        if old_range_length.positive? && !new_range.nil? && field(new_range, "length").zero?
          old_index = field(old_range, "index").to_i
          old_prefix = js_slice(old_text, 0, old_index)
          old_suffix = js_slice(old_text, old_index + old_range_length.to_i)
          prefix_length = old_prefix.length
          suffix_length = old_suffix.length
          if new_length >= prefix_length + suffix_length
            new_prefix = head(new_text, prefix_length)
            new_suffix = js_slice(new_text, new_length - suffix_length)
            if old_prefix == new_prefix && old_suffix == new_suffix
              old_middle = js_slice(old_text, prefix_length, old_length - suffix_length)
              new_middle = js_slice(new_text, prefix_length, new_length - suffix_length)
              return make_edit_splice(old_prefix, old_middle, new_middle, old_suffix)
            end
          end
        end

        nil
      end
    end
  end
end
