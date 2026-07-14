import { createResponse } from "../_shared/response.ts";
import { supabaseClient } from "../_shared/supabase-client.ts";
import { supabaseAdmin } from "../_shared/supabase-admin.ts";

Deno.serve(async (req: Request) => {
  const { url } = req;

  try {
    const taskPattern = new URLPattern({ pathname: "/audios/:uuid" });
    const matchingPath = taskPattern.exec(url);
    const uuid = matchingPath ? matchingPath.pathname.groups.uuid : null;

    if (!uuid) {
      return createResponse(400, { "error": "uuid is a required parameter" });
    }

    const { data, error } = await supabaseClient
      .from("dua_recitations")
      .select(`
        uuid,
        audio_low_quality_url,
        audio_high_quality_url,
        duration_in_ms,
        api_calls,
        reciters (
          full_name_tl,
          full_name_ar,
          profile_image_url
        ),
        dua_lines_has_recitations (
          start_time_in_ms,
          dua_line_id,
          dua_lines ( line_number )
        )
      `)
      .eq("uuid", uuid);

    if (error) {
      console.error(
        "Error while receiving dua audio for " + uuid + ", error: " +
          JSON.stringify(error),
      );
      return createResponse(500, { error: `Internal Server Error` });
    }
    if (data.length === 0) {
      console.error("Dua audio for " + uuid + " not found.");
      return createResponse(404, { error: `Not Found` });
    }
    const duaRecitation = data[0];

    const newApiCallsCount = duaRecitation.api_calls + 1;
    const { increaseError } = await supabaseAdmin.from("dua_recitations").update({
      "api_calls": newApiCallsCount,
    }).eq(
      "uuid",
      uuid,
    );
    if (increaseError) {
      console.error("Error while increasing api_calls to " + newApiCallsCount + " for audio " + uuid + ": " + JSON.stringify(increaseError));
    }

    // Sort by the line's line_number so startTimes/lineIds line up with the
    // verse order (dua_line_id order is not reliable once lines are inserted).
    const timings = (duaRecitation.dua_lines_has_recitations ?? [])
      .slice()
      .sort((a, b) => (a.dua_lines?.line_number ?? 0) - (b.dua_lines?.line_number ?? 0));

    const response = {
      uuid: duaRecitation.uuid,
      audio_low_quality_url: duaRecitation.audio_low_quality_url,
      audio_high_quality_url: duaRecitation.audio_high_quality_url,
      duration_in_ms: duaRecitation.duration_in_ms,
      reciter: duaRecitation.reciters,
      startTimes: timings.map((l) => l.start_time_in_ms),
      lineIds: timings.map((l) => l.dua_line_id),
    };

    return createResponse(200, { "data": response });
  } catch (err) {
    return new Response(String(err?.message ?? err), { status: 500 });
  }
});
