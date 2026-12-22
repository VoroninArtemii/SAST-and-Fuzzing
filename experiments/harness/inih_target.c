#include "parse_input.h"
#include "ini.h"

static int accept_entry(void *context, const char *section, const char *name,
                        const char *value
#if INI_HANDLER_LINENO
                        , int line
#endif
)
{
    (void)context;
    (void)section;
    (void)name;
    (void)value;
#if INI_HANDLER_LINENO
    (void)line;
#endif
    return 1;
}

void parse_input(const char *data, size_t size)
{
    (void)ini_parse_string_length(data, size, accept_entry, NULL);
}
