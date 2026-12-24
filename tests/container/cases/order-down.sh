. /src/tests/container/items.sh
echo "--- all from the last to the first, taken back in the same order"
all_in "${LAST_FIRST[@]}"; none_left "${LAST_FIRST[@]}"
echo "all good"
