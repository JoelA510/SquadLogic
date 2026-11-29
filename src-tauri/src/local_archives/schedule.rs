use super::{
    history,
    model::{Content, Record, Result, INVALID},
    store::{db, read_rows},
};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use uuid::Uuid;

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Score {
    home_score: u16,
    away_score: u16,
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(
    tag = "entry",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(super) enum Entry {
    Game {
        division: String,
        home_team: String,
        away_team: String,
        slot: String,
        week: u16,
        start: String,
        end: String,
        published: bool,
        score: Option<Score>,
    },
    Practice {
        division: String,
        team: String,
        slot: String,
        first_date: String,
        last_date: String,
        locked: bool,
    },
    Run {
        schedule_kind: String,
        status: String,
        stage_revision: i64,
        applied_revision: Option<i64>,
        ready: bool,
        review: Value,
    },
    Exceptions {
        schedule_kind: String,
        unplaced: Value,
        byes: Value,
    },
}

pub(super) fn exception_id(season: &str, kind: &str) -> String {
    let bytes =
        Sha256::digest(format!("SquadLogic schedule exceptions/{season}/{kind}").as_bytes());
    let mut id = [0u8; 16];
    id.copy_from_slice(&bytes[..16]);
    id[6] = (id[6] & 15) | 128;
    id[8] = (id[8] & 63) | 128;
    Uuid::from_bytes(id).to_string()
}

impl Entry {
    pub fn kind(&self) -> &'static str {
        match self {
            Self::Game { .. } => "game",
            Self::Practice { .. } => "practice",
            Self::Run { .. } => "scheduleRun",
            Self::Exceptions { .. } => "scheduleExceptions",
        }
    }
    pub fn label(&self) -> String {
        match self {
            Self::Game { week, start, .. } => format!("Week {week} game, {start}"),
            Self::Practice {
                first_date,
                last_date,
                ..
            } => format!("Practice, {first_date} to {last_date}"),
            Self::Run {
                schedule_kind,
                status,
                stage_revision,
                ..
            } => format!("{schedule_kind} review, revision {stage_revision} ({status})"),
            Self::Exceptions { schedule_kind, .. } => {
                format!("{schedule_kind} byes and unplaced fixtures")
            }
        }
    }
    pub fn references(&self, visitor: &mut impl FnMut(&str)) {
        match self {
            Self::Run { review, .. } => history::references(review, visitor),
            Self::Exceptions { unplaced, byes, .. } => {
                history::references(unplaced, visitor);
                history::references(byes, visitor);
            }
            _ => (),
        }
    }
    pub fn validate_history(&self) -> Result<()> {
        let valid = match self {
            Self::Run {
                schedule_kind,
                status,
                stage_revision,
                applied_revision,
                ready,
                review,
            } => {
                crate::local_domain::validate_portable_schedule_review(review)?;
                review["kind"] == *schedule_kind
                    && matches!(status.as_str(), "staged" | "applied" | "superseded")
                    && *stage_revision >= 0
                    && (status == "applied") == applied_revision.is_some()
                    && applied_revision.is_none_or(|r| r >= 0)
                    && (!*ready || status == "staged")
            }
            Self::Exceptions {
                schedule_kind,
                unplaced,
                byes,
            } => {
                crate::local_domain::validate_portable_schedule_review(
                    &json!({"kind":schedule_kind,"assignments":[],"unplaced":unplaced,"byes":byes,"findings":[]}),
                )?;
                true
            }
            Self::Game {
                division,
                home_team,
                away_team,
                slot,
                week,
                start,
                end,
                score,
                ..
            } => {
                [division, home_team, away_team, slot]
                    .iter()
                    .all(|s| super::model::valid_id(s))
                    && home_team != away_team
                    && *week > 0
                    && chrono::DateTime::parse_from_rfc3339(start)
                        .ok()
                        .zip(chrono::DateTime::parse_from_rfc3339(end).ok())
                        .is_some_and(|(a, b)| a < b)
                    && score
                        .as_ref()
                        .is_none_or(|s| s.home_score <= 32767 && s.away_score <= 32767)
            }
            Self::Practice {
                division,
                team,
                slot,
                first_date,
                last_date,
                ..
            } => {
                [division, team, slot]
                    .iter()
                    .all(|s| super::model::valid_id(s))
                    && chrono::NaiveDate::parse_from_str(first_date, "%Y-%m-%d").is_ok()
                    && chrono::NaiveDate::parse_from_str(last_date, "%Y-%m-%d").is_ok()
                    && first_date <= last_date
            }
        };
        if valid {
            Ok(())
        } else {
            Err(INVALID.into())
        }
    }
    pub fn validate(&self, season: &str, rows: &BTreeMap<&str, &Content>) -> Result<bool> {
        self.validate_history()?;
        let team_in = |id: &str, div: &str| matches!(rows.get(id),Some(Content::Team{division,..}) if division==div);
        let div_in =
            |id: &str| matches!(rows.get(id),Some(Content::Division{season:s,..})if s==season);
        let slot_in = |id: &str, kind: &str| matches!(rows.get(id),Some(Content::Facility{season:Some(s),data,sharing}) if data["kind"]==kind && (s==season || sharing.as_ref().is_some_and(|scope| scope.contains(season))));
        let scoped_rule_refs = |records: &Value| {
            records.as_array().into_iter().flatten().all(|row|{
            row["rules"].as_array().into_iter().flatten().all(|key|key.as_str().is_some_and(|id|
                matches!(rows.get(id),Some(Content::PracticePreference {season:owner,rule}) if owner==season && rule["teamId"]==row["teamId"])))
        })
        };
        let scoped_origins = |records: &Value, schedule_kind: &str| {
            let scope = if schedule_kind == "games" {
                "game"
            } else {
                "practice"
            };
            records.as_array().into_iter().flatten().all(|row| {
                row["origin"]["runId"].as_str().is_none_or(|id| {
                    matches!(rows.get(id), Some(Content::OperationReceipt { season: Some(owner), receipt })
                        if owner == season && super::operations::scheduler::scope(receipt) == Some(scope))
                })
            })
        };
        match self {
            Self::Run {
                review,
                schedule_kind,
                ..
            } if !scoped_origins(&review["unplaced"], schedule_kind)
                || !scoped_rule_refs(&review["unplaced"])
                || !scoped_rule_refs(&review["findings"]) =>
            {
                return Ok(false)
            }
            Self::Exceptions {
                unplaced,
                schedule_kind,
                ..
            } if !scoped_origins(unplaced, schedule_kind) || !scoped_rule_refs(unplaced) => {
                return Ok(false)
            }
            _ => (),
        }
        Ok(match self {
            Self::Game {
                division,
                home_team,
                away_team,
                slot,
                ..
            } => {
                div_in(division)
                    && team_in(home_team, division)
                    && team_in(away_team, division)
                    && slot_in(slot, "gameSlot")
            }
            Self::Practice {
                division,
                team,
                slot,
                ..
            } => div_in(division) && team_in(team, division) && slot_in(slot, "practiceSlot"),
            Self::Exceptions {
                schedule_kind,
                unplaced,
                byes,
            } => {
                let mut seen = std::collections::HashSet::new();
                let mut valid = true;
                for item in unplaced.as_array().ok_or(INVALID)? {
                    let id = item["id"].as_str().ok_or(INVALID)?;
                    let division = item["divisionId"].as_str().ok_or(INVALID)?;
                    let live = rows.get(id).is_some_and(|r| r.kind() != "removedFixture");
                    if live || !seen.insert(id) || !div_in(division) {
                        valid = false;
                        break;
                    }
                    let keys: &[&str] = if schedule_kind == "games" {
                        &["homeTeamId", "awayTeamId"]
                    } else {
                        &["teamId"]
                    };
                    if !keys.iter().all(|key| {
                        item[*key]
                            .as_str()
                            .is_some_and(|team| team_in(team, division))
                    }) {
                        valid = false;
                        break;
                    }
                }
                valid
                    && byes.as_array().ok_or(INVALID)?.iter().all(|row| {
                        row["divisionId"]
                            .as_str()
                            .zip(row["teamId"].as_str())
                            .is_some_and(|(d, t)| div_in(d) && team_in(t, d))
                    })
            }
            _ => true,
        })
    }
    pub fn assignment(&self, id: &str) -> Option<Value> {
        match self {
            Self::Game {
                division,
                home_team,
                away_team,
                slot,
                week,
                start,
                end,
                published,
                score,
            } => Some(
                json!({"id":id,"divisionId":division,"homeTeamId":home_team,"awayTeamId":away_team,"slotId":slot,"weekIndex":week,"start":start,"end":end,"published":published,"scored":score.is_some(),"score":score}),
            ),
            Self::Practice {
                division,
                team,
                slot,
                first_date,
                last_date,
                locked,
            } => Some(
                json!({"id":id,"divisionId":division,"teamId":team,"slotId":slot,"firstDate":first_date,"lastDate":last_date,"locked":locked}),
            ),
            _ => None,
        }
    }
    pub fn protected_removal(&self) -> Option<String> {
        if matches!(
            self,
            Self::Game {
                published: true,
                ..
            } | Self::Game { score: Some(_), .. }
        ) {
            Some(format!("{} has a publication or score. Unpublish it and clear its score in Games before removing it.",self.label()))
        } else if matches!(self, Self::Practice { locked: true, .. }) {
            Some(format!(
                "Unlock {} in Practices before removing it.",
                self.label()
            ))
        } else {
            None
        }
    }
    pub fn protected_reason(&self, incoming: &Self, label: &str) -> Option<String> {
        match (self,incoming){
            (Self::Game{published,score,division,home_team,away_team,slot,week,start,end,..}, Self::Game{division:d,home_team:h,away_team:a,slot:s,week:w,start:t,end:e,..})
                if (*published||score.is_some())&&(division!=d||home_team!=h||away_team!=a||slot!=s||week!=w||start!=t||end!=e)=>{
                    let requirement=match (*published,score.is_some()){(true,true)=>"Unpublish the game and clear its saved score",(true,false)=>"Unpublish the game",_=>"Clear its saved score"};
                    Some(format!("{label} is protected. {requirement} in Games, then preview the archive again before moving it."))
                }
            (Self::Practice{locked:true,..},Self::Practice{..}) if self!=incoming=>Some(format!("Unlock {label} in Practices, then preview the archive again before changing it.")),
            _=>None,
        }
    }
}

fn json_value(raw: String) -> rusqlite::Result<Value> {
    serde_json::from_str(&raw).map_err(|error| {
        rusqlite::Error::FromSqlConversionFailure(0, rusqlite::types::Type::Text, Box::new(error))
    })
}

pub(super) fn read(
    conn: &Connection,
    league: &str,
    revision: i64,
    map: &impl Fn(&str) -> String,
    baseline: &BTreeMap<String, Content>,
    result: &mut Vec<Record>,
) -> Result<()> {
    let g="SELECT g.id,g.season_id,g.division_id,g.home_team_id,g.away_team_id,g.slot_id,g.week,g.kickoff,g.end_time,g.published,x.home_score,x.away_score FROM local_games g JOIN local_seasons s ON s.id=g.season_id LEFT JOIN local_scores x ON x.game_id=g.id WHERE s.league_id=?";
    result.extend(read_rows(conn, g, league, |r| {
        let score: Option<u16> = r.get(10)?;
        Ok(Record {
            lineage: r.get(0)?,
            content: Content::Schedule {
                season: map(&r.get::<_, String>(1)?),
                data: Entry::Game {
                    division: map(&r.get::<_, String>(2)?),
                    home_team: map(&r.get::<_, String>(3)?),
                    away_team: map(&r.get::<_, String>(4)?),
                    slot: map(&r.get::<_, String>(5)?),
                    week: r.get(6)?,
                    start: r.get(7)?,
                    end: r.get(8)?,
                    published: r.get(9)?,
                    score: score
                        .map(|home_score| {
                            Ok::<_, rusqlite::Error>(Score {
                                home_score,
                                away_score: r.get(11)?,
                            })
                        })
                        .transpose()?,
                },
            },
        })
    })?);
    result.extend(read_rows(conn,"SELECT p.id,p.season_id,p.division_id,p.team_id,p.slot_id,p.first_date,p.last_date,p.locked FROM local_practices p JOIN local_seasons s ON s.id=p.season_id WHERE s.league_id=?",league,|r|Ok(Record{lineage:r.get(0)?,content:Content::Schedule{season:map(&r.get::<_,String>(1)?),data:Entry::Practice{division:map(&r.get::<_,String>(2)?),team:map(&r.get::<_,String>(3)?),slot:map(&r.get::<_,String>(4)?),first_date:r.get(5)?,last_date:r.get(6)?,locked:r.get(7)?}}}))?);
    result.extend(read_rows(conn,"SELECT id,season_id,kind,status,stage_revision,applied_revision,review FROM local_schedule_runs WHERE league_id=?",league,|r|{
        let id:String=r.get(0)?;let status:String=r.get(3)?;let local_stage:i64=r.get(4)?;
        let original=match baseline.get(&map(&id)){Some(Content::Schedule{data:Entry::Run{stage_revision,..},..})=>*stage_revision,_=>local_stage};
        let mut review=json_value(r.get(6)?)?; history::remap(&mut review,map);
        Ok(Record{lineage:id,content:Content::Schedule{season:map(&r.get::<_,String>(1)?),data:Entry::Run{schedule_kind:r.get(2)?,ready:status=="staged"&&revision==local_stage,status,stage_revision:original,applied_revision:r.get(5)?,review}}})
    })?);
    result.extend(read_rows(conn,"SELECT x.season_id,x.kind,x.unplaced,x.byes FROM local_schedule_exceptions x JOIN local_seasons s ON s.id=x.season_id WHERE s.league_id=?",league,|r|{
        let season:String=r.get(0)?;let kind:String=r.get(1)?; let mut unplaced=json_value(r.get(2)?)?;let mut byes=json_value(r.get(3)?)?;
        history::remap(&mut unplaced,map);history::remap(&mut byes,map);
        Ok(Record{lineage:exception_id(&season,&kind),content:Content::Schedule{season:map(&season),data:Entry::Exceptions{schedule_kind:kind,unplaced,byes}}})
    })?);
    Ok(())
}

pub(super) fn write(
    db_conn: &Connection,
    league: &str,
    season: &str,
    id: &str,
    item: &Entry,
    local: &impl Fn(&str) -> String,
    revision: i64,
    copy: bool,
) -> Result<()> {
    match item {
        Entry::Game {
            division,
            home_team,
            away_team,
            slot,
            week,
            start,
            end,
            published,
            score,
        } => {
            super::apply::wrote(db_conn.execute("INSERT INTO local_games(id,season_id,division_id,home_team_id,away_team_id,slot_id,week,kickoff,end_time,published) VALUES (?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET division_id=excluded.division_id,home_team_id=excluded.home_team_id,away_team_id=excluded.away_team_id,slot_id=excluded.slot_id,week=excluded.week,kickoff=excluded.kickoff,end_time=excluded.end_time,published=excluded.published WHERE season_id=excluded.season_id",params![id,season,local(division),local(home_team),local(away_team),local(slot),week,start,end,published]))?;
            if let Some(v) = score {
                db(db_conn.execute("INSERT INTO local_scores(game_id,home_score,away_score) VALUES (?,?,?) ON CONFLICT(game_id) DO UPDATE SET home_score=excluded.home_score,away_score=excluded.away_score",params![id,v.home_score,v.away_score]))?;
            } else {
                db(db_conn.execute("DELETE FROM local_scores WHERE game_id=?", [id]))?;
            }
        }
        Entry::Practice {
            division,
            team,
            slot,
            first_date,
            last_date,
            locked,
        } => {
            super::apply::wrote(db_conn.execute("INSERT INTO local_practices(id,season_id,division_id,team_id,slot_id,first_date,last_date,locked) VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET division_id=excluded.division_id,team_id=excluded.team_id,slot_id=excluded.slot_id,first_date=excluded.first_date,last_date=excluded.last_date,locked=excluded.locked WHERE season_id=excluded.season_id",params![id,season,local(division),local(team),local(slot),first_date,last_date,locked]))?;
        }
        Entry::Run {
            schedule_kind,
            status,
            stage_revision,
            applied_revision,
            ready,
            review,
        } => {
            let stage = if status == "staged" {
                if copy && *ready {
                    revision
                } else {
                    revision.checked_sub(1).filter(|n| *n >= 0).ok_or(INVALID)?
                }
            } else {
                *stage_revision
            };
            let mut record = review.clone();
            history::remap(&mut record, local);
            super::apply::wrote(db_conn.execute("INSERT INTO local_schedule_runs(id,league_id,season_id,kind,status,stage_revision,applied_revision,review) VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET status=excluded.status,stage_revision=excluded.stage_revision,applied_revision=excluded.applied_revision,review=excluded.review WHERE league_id=excluded.league_id AND season_id=excluded.season_id AND kind=excluded.kind",params![id,league,season,schedule_kind,status,stage,applied_revision,record.to_string()]))?;
        }
        Entry::Exceptions {
            schedule_kind,
            unplaced,
            byes,
        } => {
            let mut list = unplaced.clone();
            let mut skips = byes.clone();
            history::remap(&mut list, local);
            history::remap(&mut skips, local);
            db(db_conn.execute("INSERT INTO local_schedule_exceptions(season_id,kind,unplaced,byes) VALUES (?,?,?,?) ON CONFLICT(season_id,kind) DO UPDATE SET unplaced=excluded.unplaced,byes=excluded.byes",params![season,schedule_kind,list.to_string(),skips.to_string()]))?;
        }
    }
    Ok(())
}
