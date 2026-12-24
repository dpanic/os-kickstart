. /src/tests/container/items.sh
echo "--- all from the first to the last, taken back the other way round"
all_in "${ITEMS[@]}"; none_left "${LAST_FIRST[@]}"
echo "all good"
