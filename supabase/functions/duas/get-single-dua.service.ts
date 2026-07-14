import SupabaseClient from "https://esm.sh/v135/@supabase/supabase-js@2.7.1/dist/module/SupabaseClient.js";
import { validateLanguageCodes } from "../_shared/languages.service.ts";
import { createResponse } from "../_shared/response.ts";
import { formatDuaInfos, formatDuaLines } from "./dua.utils.ts";
import { Dua, DuaView } from "./duas.model.ts";
import { supabaseAdmin } from "../_shared/supabase-admin.ts";

export async function getDua(
  supabaseClient: SupabaseClient,
  routeName: string,
  languageCodes: string[],
): Promise<Response> {
  const errorResponse = await validateLanguageCodes(languageCodes);
  if (errorResponse) {
    return errorResponse;
  }

  const { data: duas, error } = await supabaseClient
    .from("duas")
    .select(`
            slug,
            background_image_low_quality_url,
            background_image_high_quality_url,
            narrator,
            book,
            tags,
            dua_infos (
                title,
                description,
                seo_description,
                language_code,
                word_count
            ),
            dua_lines (
                id,
                line_number,
                type,
                repetitions_number,
                begin_of_section,
                dua_line_texts (
                    text,
                    language_code,
                    section_title
                )
            ),
            dua_recitations (
                uuid,
                duration_in_ms,
                reciters (
                    full_name_tl,
                    full_name_ar,
                    profile_image_url
                )
            ),
  collection_has_duas!left (
    collection_id,
    collections (
      id,
      slug,
      image_url,
      type,
      collection_translations ( language_code, title, description, seo_description )
    )
  )
        `)
    .eq("slug", routeName)
    .filter("dua_infos.language_code", "in", `(${languageCodes.join(",")})`)
    .filter(
      "dua_lines.dua_line_texts.language_code",
      "in",
      `(${languageCodes.join(",")})`,
    )
    .order("line_number", { referencedTable: "dua_lines", ascending: true })
    .order("audio_plays", {
      referencedTable: "dua_recitations",
      ascending: false,
    });

  if (error) {
    console.error(
      "Error while receiving single dua " + routeName + ", error: " +
        JSON.stringify(error),
    );
    return createResponse(500, { error: `Internal Server Error` });
  }

  if (duas.length === 0) {
    return createResponse(404, { error: "Not Found" });
  }

  const dua = duas[0] as unknown as Dua;
  
  // Fire-and-forget: atomic increment so it doesn't block the response
  supabaseAdmin.rpc("increment_dua_api_calls", { p_slug: routeName }).then(({ error: increaseError }) => {
    if (increaseError) {
      console.error("Error while increasing api_calls for " + routeName + ": " + JSON.stringify(increaseError));
    }
  });

  const { title, description, seoDescription, wordCount } = formatDuaInfos(dua.dua_infos);
  const lines = formatDuaLines(dua.dua_lines!);

    const collectionsRaw = (dua.collection_has_duas ?? [])
      .map((chd: any) => chd.collections)
      .filter(Boolean);

    const seen = new Set<string>();
    const collectionsView = collectionsRaw.filter((c: any) => {
      if (seen.has(c.id)) return false;
      seen.add(c.id);
      return true;
    }).map((c: any) => {
      const tTitle: Record<string, string | null> = {};
      const tDesc: Record<string, string | null> = {};
      const tSeo: Record<string, string | null> = {};
      (c.collection_translations ?? []).forEach((tr: any) => {
        tTitle[tr.language_code] = tr.title ?? null;
        tDesc[tr.language_code] = tr.description ?? null;
        tSeo[tr.language_code] = tr.seo_description ?? null;
      });
      return {
        id: c.id,
        slug: c.slug,
        image_url: c.image_url,
        type: c.type,
        title: tTitle,
        description: tDesc,
        seo_description: tSeo,
      };
    });

  const formattedDua: DuaView = {
    slug: dua.slug,
    image_url: dua.background_image_high_quality_url,
    narrator: dua.narrator,
    book: dua.book,
    title,
    description,
    seo_description: seoDescription,
    word_count: wordCount,
    tags: dua.tags,
    languages: languageCodes,
    recitations: dua.dua_recitations!,
    lines,
    collections: collectionsView,
  };

  return createResponse(200, { "data": formattedDua });
}
