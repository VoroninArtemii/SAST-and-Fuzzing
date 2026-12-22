#include "parse_input.h"
#include "cJSON.h"

void parse_input(const char *data, size_t size)
{
    cJSON *root = cJSON_ParseWithLength(data, size + 1);
    cJSON_Delete(root);
}
